import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

// Set to true to enable dashboard debug mode for all three profile types.
private let homeDashboardDebugEnabled = false

nonisolated private struct HomeDashboardDebugRandom: RandomNumberGenerator {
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
    fileprivate var symbol: String {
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
    fileprivate var tint: Color {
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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
        fiaServerURL: URL = URL(string: AppServerConfig.baseURL(port: AppServerConfig.archivesPort, path: ""))!,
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
                .blur(radius: showsCircuits && blursCircuitBackground ? 4 : 0)
                .allowsHitTesting(!showsCircuits && !showsDrivers && !showsTeams && !showsEngineSuppliers)
                .accessibilityHidden(showsCircuits || showsDrivers || showsTeams || showsEngineSuppliers)
            if showsCircuits {
                Rectangle()
                    .fill(.black.opacity(blursCircuitBackground ? 0.42 : 0.14))
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                    .zIndex(1)
                circuitPage {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        blursCircuitBackground = false
                        showsCircuits = false
                        lapReplay = nil
                    }
                }
                .transition(.asymmetric(
                    insertion: .identity,
                    removal: reduceMotion ? .opacity : .offset(y: 35).combined(with: .opacity)
                ))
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
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { showsDrivers = false }
                }
                .transition(.opacity)
                .zIndex(4)
            }
            if showsTeams {
                HomeTeamDirectory(serverURL: fiaServerURL) {
                    HomeHaptics.navigation()
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { showsTeams = false }
                }
                .transition(.opacity)
                .zIndex(4)
            }
            if showsEngineSuppliers {
                HomeTeamDirectory(serverURL: fiaServerURL, isEngineDirectory: true) {
                    HomeHaptics.navigation()
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { showsEngineSuppliers = false }
                }
                .transition(.opacity)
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
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header
                        .modifier(HomeEntrance(visible: hasAppeared, reduceMotion: reduceMotion, delay: 0))
                    raceCard
                        .modifier(HomeEntrance(visible: hasAppeared, reduceMotion: reduceMotion, delay: 0.05))
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text("Explorer")
                                .font(.title3.weight(.semibold))
                            Spacer()
                            Text("SAISON \(String(season))")
                                .font(.caption2.weight(.medium))
                                .tracking(1.5)
                                .foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: columns(for: geometry.size.width), spacing: 14) {
                            ForEach(Array(Self.features.enumerated()), id: \.element.id) { index, route in
                                routeControl(route) {
                                    featureCard(route)
                                }
                                .buttonStyle(HomePressStyle())
                                .modifier(HomeEntrance(
                                    visible: hasAppeared,
                                    reduceMotion: reduceMotion,
                                    delay: 0.10 + Double(index) * 0.035
                                ))
                                if route == .statistics {
                                    Button {
                                        HomeHaptics.navigation()
                                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                                            showsEngineSuppliers = true
                                        }
                                    } label: {
                                        featureCard(title: "Motoristes", subtitle: "Fournisseurs, résultats et écuries équipées",
                                                    symbol: "engine.combustion", tint: .orange)
                                    }
                                    .buttonStyle(HomePressStyle())
                                    .modifier(HomeEntrance(visible: hasAppeared, reduceMotion: reduceMotion,
                                                           delay: 0.10 + Double(index + 1) * 0.035))
                                }
                            }
                        }
                    }
                    HStack(spacing: 8) {
                        Image(systemName: "waveform.path")
                        Text("Live Timing")
                        Text("·").accessibilityHidden(true)
                        Text("FIA")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
                }
                .padding(.horizontal, geometry.size.width < 380 ? 18 : 24)
                .padding(.top, 18)
                .padding(.bottom, 32)
                .frame(maxWidth: 980)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        .background { HomeBackground() }
            .onAppear { hasAppeared = true }
            .onChange(of: season) { path.removeAll() }
        .onChange(of: path.count) { previous, current in
            if current > previous { HomeHaptics.navigation() }
        }
    }
    @ViewBuilder
    private func routeControl<Label: View>(
        _ route: FormuliveHomeRoute,
        @ViewBuilder label: () -> Label
    ) -> some View {
        if route == .raceControl {
            Button {
                HomeHaptics.navigation()
                blursCircuitBackground = false
                showsCircuits = true
            } label: { label() }
        } else if route == .statistics {
            Button {
                HomeHaptics.navigation()
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { showsTeams = true }
            } label: { label() }
        } else if route == .results {
            Button {
                HomeHaptics.navigation()
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { showsDrivers = true }
            } label: { label() }
        } else if let onOpen {
            Button {
                HomeHaptics.navigation()
                onOpen(route)
            } label: { label() }
        } else {
            NavigationLink(value: route) { label() }
        }
    }
    private static var features: [FormuliveHomeRoute] {
        [.standings, .statistics, .results, .raceControl, .technical, .documents]
    }
    private func columns(for width: CGFloat) -> [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize || width < 350 ? 1 : (width >= 760 ? 3 : 2)
        return Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: count)
    }
    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                Text("VOTRE PADDOCK")
                    .font(.caption2.weight(.semibold))
                    .tracking(2.8)
                    .foregroundStyle(.secondary)
                Text("Accueil")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
            }
            Spacer(minLength: 0)
            Menu {
                Picker("Saison", selection: seasonBinding.homeHapticSelection) {
                    ForEach(seasons, id: \.self) { year in
                        Text(String(year)).tag(year)
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Text(String(season)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 46)
                .modifier(HomeGlass(radius: 24))
            }
            .tint(.white)
            .accessibilityLabel(Text("Saison \(String(season))"))
            .accessibilityHint(Text("Choisir une autre saison"))
        }
    }
    private var raceCard: some View {
        routeControl(.raceCenter) {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 8) {
                    Image(systemName: "flag.checkered")
                        .foregroundStyle(.cyan)
                    Text("CENTRE DE COURSE")
                        .tracking(1.7)
                    Spacer()
                    if meeting?.isLive == true {
                        HStack(spacing: 5) {
                            Circle().fill(.green).frame(width: 6, height: 6)
                            Text("EN DIRECT")
                        }
                        .foregroundStyle(.green)
                        .accessibilityElement(children: .combine)
                    }
                }
                .font(.caption2.weight(.semibold))
                VStack(alignment: .leading, spacing: 8) {
                    if let meeting {
                        Text(meeting.title)
                            .font(.system(.title, design: .rounded, weight: .bold))
                        Text(meeting.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Au cœur de la course.")
                            .font(.system(.title, design: .rounded, weight: .bold))
                        Text("Retrouvez le circuit, les sessions et le chronométrage.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("Ouvrir le centre de course")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 38, height: 38)
                        .background(.white.opacity(0.09), in: Circle())
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .topTrailing) {
                RadialGradient(
                    colors: [.cyan.opacity(0.16), .clear],
                    center: .topTrailing, startRadius: 0, endRadius: 300
                )
            }
            .modifier(HomeGlass(radius: 30))
        }
        .buttonStyle(HomePressStyle())
    }
    private func featureCard(_ route: FormuliveHomeRoute) -> some View {
        featureCard(title: route.title, subtitle: route.subtitle, symbol: route.symbol, tint: route.tint)
    }

    private func featureCard(title: LocalizedStringKey, subtitle: LocalizedStringKey, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(alignment: .top) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 44, height: 44)
                    .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 4)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 172, alignment: .topLeading)
        .modifier(HomeGlass(radius: 25))
        .contentShape(RoundedRectangle(cornerRadius: 25))
        .accessibilityElement(children: .combine)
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
         fiaServerURL: URL = URL(string: AppServerConfig.baseURL(port: AppServerConfig.archivesPort, path: ""))!) {
        self.init(season: season, meeting: meeting, onOpen: onOpen,
                  circuitsForSeason: circuitsForSeason, fiaServerURL: fiaServerURL) { route, _ in
            FormuliveHomePendingView(route: route)
        }
    }
}
// MARK: - Driver directory and F1DB resources

nonisolated private struct HomeDriverArchive: Decodable, Sendable {
    struct Source: Decodable, Sendable {
        let name: String
        let version: String
        let url: URL
        let license: String
        let licenseURL: URL
        let throughDate: String
        let scoringURL: URL
        let scoringNotes: String
    }

    struct Driver: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let fullName: String
        let abbreviation: String?
        let permanentNumber: String?
        let nationality: String
        let countryCode: String
        let birthCountryCode: String?
        let birthCountryName: String?
        let dateOfBirth: String?
        let dateOfDeath: String?
        let placeOfBirth: String?
        let bestChampionshipPosition: Int?
        let bestStartingGridPosition: Int?
        let bestRaceResult: Int?
        let bestSprintRaceResult: Int?
        let totalChampionshipWins: Int
        let totalRaceEntries: Int
        let totalRaceStarts: Int
        let totalRaceWins: Int
        let totalPodiums: Int
        let totalPoints: Double
        let totalChampionshipPoints: Double
        let totalPolePositions: Int
        let totalFastestLaps: Int
        let totalRaceLaps: Int
        let totalSprintRaceStarts: Int
        let totalSprintRaceWins: Int
        let totalDriverOfTheDay: Int
        let totalGrandSlams: Int
        let modernPoints: Double
        let seasons: [Season]
        let eventResource: String
        let eventOffset: UInt64
        let eventLength: Int
    }

    struct Season: Decodable, Identifiable, Sendable {
        var id: Int { year }
        let year: Int
        let positionText: String?
        let championshipWon: Bool
        let championshipPoints: Double?
        let totalPoints: Double
        let modernPoints: Double
        let constructors: [String]
        let totalRaceStarts: Int
        let totalRaceWins: Int
        let totalPodiums: Int
        let totalPolePositions: Int
        let totalFastestLaps: Int
        let totalRaceLaps: Int
        let totalSprintRaceStarts: Int
        let totalSprintRaceWins: Int
        let totalDriverOfTheDay: Int
        let totalGrandSlams: Int
    }

    struct GrandPrix: Decodable, Sendable {
        let id: Int
        let year: Int
        let round: Int
        let name: String
        let date: String
        let grandPrixId: String?
        let circuitId: String?
    }

    struct Participation: Decodable, Identifiable, Sendable {
        enum Session: String, CaseIterable, Sendable {
            case race, sprint, grid, sprintGrid, qualifying, qualifying1, qualifying2, preQualifying
            case sprintQualifying, practice1, practice2, practice3, practice4, warmUp
            case fastestLap, pitStops, driverOfTheDay, standing

            var title: String {
                switch self {
                case .race: "Course"
                case .sprint: "Sprint"
                case .grid: "Grille"
                case .sprintGrid: "Grille du sprint"
                case .qualifying: "Qualifications"
                case .qualifying1: "Qualifications 1"
                case .qualifying2: "Qualifications 2"
                case .preQualifying: "Préqualifications"
                case .sprintQualifying: "Qualifications sprint"
                case .practice1: "Essais libres 1"
                case .practice2: "Essais libres 2"
                case .practice3: "Essais libres 3"
                case .practice4: "Essais libres 4"
                case .warmUp: "Warm-up"
                case .fastestLap: "Meilleur tour"
                case .pitStops: "Arrêts aux stands"
                case .driverOfTheDay: "Pilote du jour"
                case .standing: "Classement du championnat après le GP"
                }
            }
        }

        struct Result: Decodable, Sendable {
            let positionNumber: Int?
            let positionText: String?
            let driverNumber: String?
            let constructorId: String?
            let entrantIds: [String]?
            let reasonRetired: String?
            let laps: Int?
            let lap: Int?
            let stop: Int?
            let time: String?
            let timePenalty: String?
            let gap: String?
            let q1: String?
            let q2: String?
            let q3: String?
            let gridPositionText: String?
            let positionsGained: Int?
            let points: Double?
            let modernPoints: Double?
            let fastestLap: Bool?
            let polePosition: Bool?
            let driverOfTheDay: Bool?
            let grandSlam: Bool?
            let sharedCar: Bool?
        }

        var id: Int { raceId }
        let raceId: Int
        let sessions: [Session: [Result]]

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Key.self)
            raceId = try container.decode(Int.self, forKey: Key(stringValue: "raceId"))
            var result: [Session: [Result]] = [:]
            for session in Session.allCases {
                result[session] = try container.decodeIfPresent([Result].self, forKey: Key(stringValue: session.rawValue))
            }
            sessions = result
        }

        private struct Key: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }
    }

    let schemaVersion: Int
    let source: Source
    let drivers: [Driver]
    let constructors: [String: String]
    let entrants: [String: String]
    let events: [GrandPrix]

    var grandsPrixPerYear: [Int: Int] {
        events.reduce(into: [:]) { $0[$1.year, default: 0] += 1 }
    }
    let latestRaceDriverIDs: [String]?

    @concurrent static func load() async throws -> Self {
        guard let url = Bundle.main.url(forResource: "F1Drivers", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let archive = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url, options: .mappedIfSafe))
        guard archive.schemaVersion == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return archive
    }

    @concurrent static func participations(for driver: Driver) async throws -> [Participation] {
        guard let url = Bundle.main.url(forResource: driver.eventResource, withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try file.seek(toOffset: driver.eventOffset)
        guard let data = try file.read(upToCount: driver.eventLength), data.count == driver.eventLength else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try JSONDecoder().decode([Participation].self, from: data)
    }

    static func nameKey(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
            .filter { $0.isLetter || $0.isNumber }
    }
}

nonisolated private struct HomeDriverMedia: Decodable, Sendable {
    struct Portrait: Decodable, Sendable {
        let url: URL
        let transparent: Bool
        let credit: String
        let page: URL
        let depictsCar: Bool?
    }

    let portraits: [String: Portrait]
    let flags: [String: String]
    let teamLogos: [String: TeamLogo]?
    let engineLogos: [String: TeamLogo]?

    struct TeamLogo: Decodable, Sendable {
        let png: String
        let source: URL
        let accent: String?
        let needsGlow: Bool?

        var image: UIImage? {
            Data(base64Encoded: png).flatMap { UIImage(data: $0) }
        }

        var glow: Color? {
            needsGlow == true ? HomeLapTimesChart.teamColour(accent) : nil
        }
    }

    init(portraits: [String: Portrait] = [:], flags: [String: String] = [:]) {
        self.portraits = portraits
        self.flags = flags
        teamLogos = nil
        engineLogos = nil
    }

    @concurrent static func load() async -> Self {
        guard let url = Bundle.main.url(forResource: "F1DriverMedia", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let media = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return media
    }
}

nonisolated private struct HomeTeamArchive: Decodable, Sendable {
    struct Source: Decodable, Sendable {
        let name: String
        let version: String
        let url: URL
        let license: String
        let licenseURL: URL
        let throughDate: String
    }

    struct Team: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let fullName: String
        let country: String?
        let seasons: [Season]
        let identities: [Int: Identity]?
        let aliases: [String]?
        let logoIDs: [String]?

        var firstYear: Int { seasons.first?.year ?? 0 }
        var lastYear: Int { seasons.last?.year ?? 0 }
        var years: Set<Int> { Set(seasons.map(\.year)) }
        var period: String { firstYear == lastYear ? String(firstYear) : "\(firstYear)–\(lastYear)" }

        func season(_ year: Int) -> Season? { seasons.first { $0.year == year } }

        func identity(in year: Int?) -> Identity {
            identities?[year ?? lastYear] ?? Identity(id: id, name: name, fullName: fullName)
        }

        func engineLogoIDs(in year: Int?) -> [String] {
            year.flatMap { identities?[$0]?.logoIDs } ?? logoIDs ?? [id]
        }

        var brandingHistory: [BrandingEra] {
            guard let identities, Set(identities.values).count > 1 else { return [] }
            var eras: [BrandingEra] = []
            for season in seasons {
                let identity = identity(in: season.year)
                if let last = eras.last, last.identity == identity, last.end + 1 == season.year {
                    eras[eras.count - 1].end = season.year
                } else {
                    eras.append(BrandingEra(identity: identity, start: season.year, end: season.year))
                }
            }
            return eras
        }

        func matches(_ query: String) -> Bool {
            let compactQuery = query.filter { !$0.isWhitespace }
            func contains(_ name: String) -> Bool {
                name.localizedStandardContains(query) ||
                    name.filter { !$0.isWhitespace }.localizedStandardContains(compactQuery)
            }
            if ([name, fullName, country ?? ""] + (aliases ?? [])).contains(where: contains) {
                return true
            }
            return identities?.values.contains {
                contains($0.name) || contains($0.fullName)
            } ?? false
        }

        func record(years: Set<Int>?) -> Record {
            let selected = years.map { years in seasons.filter { years.contains($0.year) } } ?? seasons
            return Record(seasons: selected)
        }
    }

    struct Identity: Codable, Hashable, Sendable {
        let id: String
        let name: String
        let fullName: String
        var logoIDs: [String]? = nil
    }

    struct BrandingEra: Identifiable {
        var id: Int { start }
        let identity: Identity
        let start: Int
        var end: Int

        var period: String { start == end ? String(start) : "\(start)–\(end)" }
    }

    struct Season: Decodable, Identifiable, Sendable {
        var id: Int { year }
        let year: Int
        let rank: Int?
        let championshipPoints: Double?
        let champion: Bool
        let races: [Race]
    }

    struct Race: Decodable, Identifiable, Sendable {
        let id: Int
        let starts: Int
        let wins: Int
        let podiums: Int
        let poles: Int
        let fastestLaps: Int
        let retirements: Int
        let laps: Int
        let points: Double
        let modernPoints: Double
        let sprintWins: Int
        let rank: Int?
        let championshipPoints: Double?
        let driverIDs: [String]
        let engines: [String]
        let clientIDs: [String]?
        let driverPositions: [String: String]?
    }

    struct Record {
        let seasons: [Season]
        let races: [Race]

        init(seasons: [Season]) {
            self.seasons = seasons
            races = seasons.flatMap(\.races)
        }

        var drivers: [String: Int] {
            races.reduce(into: [:]) { result, race in
                for id in race.driverIDs { result[id, default: 0] += 1 }
            }
        }

        var engines: [String] { Set(races.flatMap(\.engines)).sorted() }

        var clientStarts: [String: Int] {
            seasons.reduce(into: [:]) { starts, season in
                for race in season.races {
                    let clients = Set((race.clientIDs ?? []).map {
                        HomeTeamArchive.directoryID(for: $0, in: season.year)
                    })
                    for id in clients { starts[id, default: 0] += 1 }
                }
            }
        }
    }

    let schemaVersion: Int
    let source: Source
    let teams: [Team]
    let engineSuppliers: [Team]?

    var engineArchive: Self {
        Self(schemaVersion: schemaVersion, source: source, teams: engineSuppliers ?? [], engineSuppliers: nil)
    }

    var latestYear: Int { teams.map(\.lastYear).max() ?? 0 }

    // An archive ID can cover several unrelated stints, so map each season independently.
    static func directoryID(for id: String, in year: Int) -> String {
        switch id {
        case "toro-rosso", "alphatauri", "rb": "racing-bulls"
        case "bmw-sauber", "kick-sauber": "sauber"
        case "alfa-romeo" where (2019...2023).contains(year): "sauber"
        case "renault" where (2016...2020).contains(year): "alpine"
        case "racing-point": "aston-martin"
        case "aston-martin" where year < 2021: "aston-martin-original"
        case "lotus-racing": "caterham"
        case "virgin", "marussia": "manor"
        case "footwork": "arrows"
        default: id
        }
    }

    func team(for id: String) -> Team? {
        if let team = teams.first(where: { $0.id == id }) { return team }
        return teams.first { $0.identities?.values.contains { $0.id == id } == true }
    }

    private func groupedTeams() throws -> [Team] {
        let originals = Dictionary(uniqueKeysWithValues: teams.map { ($0.id, $0) })
        var byTeam: [String: [Season]] = [:]
        var identities: [String: [Int: Identity]] = [:]
        for team in teams {
            let identity = Identity(id: team.id, name: team.name, fullName: team.fullName)
            for season in team.seasons {
                let id = Self.directoryID(for: team.id, in: season.year)
                guard identities[id]?[season.year] == nil else { throw CocoaError(.fileReadCorruptFile) }
                byTeam[id, default: []].append(season)
                identities[id, default: [:]][season.year] = identity
            }
        }
        return try byTeam.keys.sorted().map { id in
            let seasons = (byTeam[id] ?? []).sorted { $0.year < $1.year }
            guard let lastYear = seasons.last?.year, let names = identities[id],
                  let latest = names[lastYear], let original = originals[id] ?? originals[latest.id] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let usesAliases = names.values.contains { $0.id != id }
            return Team(id: id, name: original.name, fullName: original.fullName, country: original.country,
                        seasons: seasons, identities: usesAliases ? names : nil, aliases: nil, logoIDs: nil)
        }
    }

    @concurrent static func load() async throws -> Self {
        guard let url = Bundle.main.url(forResource: "F1Teams", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let archive = try JSONDecoder().decode(Self.self, from: data)
        guard archive.schemaVersion == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return Self(schemaVersion: archive.schemaVersion, source: archive.source,
                    teams: try archive.groupedTeams(), engineSuppliers: archive.engineSuppliers)
    }
}

nonisolated private enum HomeTeamMetric: String, CaseIterable, Codable, Identifiable, Sendable {
    case titles = "Titres mondiaux"
    case seasons = "Saisons disputées"
    case rank = "Classement"
    case grandsPrix = "Grands Prix"
    case starts = "Départs voitures"
    case wins = "Victoires"
    case podiums = "Podiums"
    case poles = "Poles"
    case fastestLaps = "Meilleurs tours"
    case points = "Points marqués"
    case championship = "Points au championnat"
    case modernPoints = "Points · barème 2026"
    case retirements = "Abandons"
    case sprintWins = "Victoires en sprint"
    case laps = "Tours parcourus"
    case winRate = "Taux de victoires"
    case poleRate = "Taux de poles"
    case finishRate = "Taux d’arrivées"
    case scoringRaces = "GP dans les points"
    case podiumRaces = "GP avec podium"
    case pointsPerRace = "Points par GP"
    case startsPerRace = "Départs par GP"
    case lapsPerStart = "Tours par départ"
    case driverCount = "Pilotes différents"
    case clientCount = "Écuries équipées · total"
    case bestSeasonPoints = "Record de points sur une saison"
    case bestSeasonWins = "Record de victoires sur une saison"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .titles, .wins, .winRate, .bestSeasonWins: "trophy"
        case .rank, .podiums, .podiumRaces: "medal"
        case .seasons: "calendar"
        case .poles, .fastestLaps, .poleRate: "stopwatch"
        case .points, .championship, .modernPoints, .pointsPerRace, .scoringRaces, .bestSeasonPoints: "chart.bar"
        case .retirements: "exclamationmark.circle"
        case .finishRate: "checkmark.circle"
        case .driverCount: "person.2"
        case .clientCount: "car.side"
        case .sprintWins: "bolt"
        default: "flag.checkered"
        }
    }

    var span: Int {
        [.points, .championship, .modernPoints, .laps, .pointsPerRace,
         .winRate, .poleRate, .finishRate, .bestSeasonPoints, .bestSeasonWins].contains(self) ? 3 : 2
    }
    var preferredValueIsLower: Bool { self == .rank || self == .retirements }
    var isRate: Bool { [.winRate, .poleRate, .finishRate].contains(self) }

    var explanation: String {
        switch self {
        case .titles: "Titres constructeurs recensés depuis la création du championnat en 1958. En vue annuelle, le total va jusqu’à la saison affichée."
        case .seasons: "Saisons avec au moins un départ. En vue annuelle, le total va jusqu’à la saison affichée."
        case .rank: "Place officielle au championnat constructeurs pour la saison affichée. En vue Total, le classement est celui de la saison actuelle."
        case .grandsPrix: "Grands Prix auxquels au moins une voiture du constructeur a pris le départ."
        case .starts: "Départs en Grand Prix, comptés par voiture. Une voiture partagée entre plusieurs pilotes compte une fois."
        case .wins: "Grands Prix remportés par au moins une voiture du constructeur."
        case .podiums: "Voitures classées dans les trois premières positions en Grand Prix."
        case .poles: "Positions de pole en Grand Prix, telles qu’elles figurent dans les résultats historiques."
        case .fastestLaps: "Grands Prix dans lesquels une voiture du constructeur a signé le meilleur tour."
        case .points: "Somme des points des voitures dans les résultats de course et de sprint."
        case .championship: "Points retenus au classement officiel des constructeurs, avec les règles et sanctions de chaque époque. Lorsqu’un constructeur apparaît plusieurs fois avec différents moteurs, sa meilleure ligne de classement est utilisée."
        case .modernPoints: "Points des voitures en Grand Prix et en sprint recalculés au barème FIA 2026."
        case .retirements: "Voitures ayant pris le départ et abandonné sans être classées."
        case .sprintWins: "Courses sprint remportées, selon les résultats archivés."
        case .laps: "Tours de course parcourus, comptés par voiture."
        case .winRate: "Part des Grands Prix disputés qui ont été remportés."
        case .poleRate: "Part des Grands Prix disputés avec une pole recensée."
        case .finishRate: "Part des départs voitures sans abandon recensé."
        case .scoringRaces: "Nombre de Grands Prix où les voitures ont marqué des points, sprint compris."
        case .podiumRaces: "Nombre de Grands Prix avec au moins une voiture sur le podium."
        case .pointsPerRace: "Points de course et de sprint par Grand Prix disputé."
        case .startsPerRace: "Nombre moyen de voitures au départ par Grand Prix disputé."
        case .lapsPerStart: "Nombre moyen de tours de course par départ voiture."
        case .driverCount: "Nombre de pilotes distincts ayant pris le départ."
        case .clientCount: "Nombre d’écuries distinctes ayant pris le départ avec ce moteur. Les changements de nom regroupés comptent une fois."
        case .bestSeasonPoints: "Plus grand total de points de course et de sprint obtenu sur une saison."
        case .bestSeasonWins: "Plus grand nombre de Grands Prix remportés sur une saison."
        }
    }

    func value(_ record: HomeTeamArchive.Record) -> Double? {
        guard !record.seasons.isEmpty else { return nil }
        switch self {
        case .titles: return Double(record.seasons.filter(\.champion).count)
        case .seasons: return Double(record.seasons.count)
        case .rank: return record.seasons.compactMap(\.rank).min().map(Double.init)
        case .championship:
            let values = record.seasons.compactMap(\.championshipPoints)
            return values.isEmpty ? nil : values.reduce(0, +)
        case .driverCount: return Double(Set(record.races.flatMap(\.driverIDs)).count)
        case .clientCount: return Double(record.clientStarts.count)
        case .bestSeasonPoints: return record.seasons.map { $0.races.reduce(0) { $0 + $1.points } }.max()
        case .bestSeasonWins: return record.seasons.map { Double($0.races.reduce(0) { $0 + $1.wins }) }.max()
        case .winRate, .poleRate, .pointsPerRace, .startsPerRace:
            guard !record.races.isEmpty else { return nil }
            return record.races.compactMap(raceValue).reduce(0, +) / Double(record.races.count)
        case .finishRate, .lapsPerStart:
            let starts = record.races.reduce(0) { $0 + $1.starts }
            guard starts > 0 else { return nil }
            let total = record.races.reduce(0) { $0 + (self == .finishRate ? $1.starts - $1.retirements : $1.laps) }
            return Double(max(0, total)) / Double(starts)
        default:
            return record.races.compactMap(raceValue).reduce(0, +)
        }
    }

    func raceValue(_ race: HomeTeamArchive.Race) -> Double? {
        switch self {
        case .grandsPrix: return 1
        case .starts: return Double(race.starts)
        case .wins: return Double(race.wins)
        case .podiums: return Double(race.podiums)
        case .poles: return Double(race.poles)
        case .fastestLaps: return Double(race.fastestLaps)
        case .points: return race.points
        case .championship: return race.championshipPoints
        case .modernPoints: return race.modernPoints
        case .rank: return race.rank.map(Double.init)
        case .retirements: return Double(race.retirements)
        case .sprintWins: return Double(race.sprintWins)
        case .laps: return Double(race.laps)
        case .scoringRaces: return race.points > 0 ? 1 : 0
        case .podiumRaces: return race.podiums > 0 ? 1 : 0
        case .winRate: return Double(race.wins)
        case .poleRate: return Double(race.poles)
        case .pointsPerRace: return race.points
        case .startsPerRace: return Double(race.starts)
        case .lapsPerStart: return race.starts > 0 ? Double(race.laps) / Double(race.starts) : nil
        case .finishRate: return race.starts > 0 ? Double(max(0, race.starts - race.retirements)) / Double(race.starts) : nil
        case .driverCount, .clientCount, .bestSeasonPoints, .bestSeasonWins: return nil
        case .titles, .seasons: return nil
        }
    }

    func formatted(_ value: Double?) -> String {
        guard let value else { return "—" }
        if self == .rank { return "P\(Int(value))" }
        if isRate { return value.formatted(.percent.precision(.fractionLength(0...1))) }
        return value.formatted(.number.precision(.fractionLength(0...2)))
    }
}

private func homeConstructorColour(_ team: String, media: HomeDriverMedia, isEngine: Bool = false) -> Color {
    let colourID = isEngine && team == "honda-rbpt" ? "honda" : team
    if isEngine, let accent = HomeLapTimesChart.teamColour(media.engineLogos?[colourID]?.accent) { return accent }
    if colourID == "red-bull" || (isEngine && ["rbpt", "red-bull-ford"].contains(colourID)),
       let blue = HomeLapTimesChart.teamColour("3671C6") { return blue }
    if let accent = HomeLapTimesChart.teamColour(media.teamLogos?[colourID]?.accent) { return accent }
    let hue = colourID.utf8.reduce(UInt32(0)) { ($0 &* 31) &+ UInt32($1) }
    return Color(hue: Double(hue % 360) / 360, saturation: 0.58, brightness: 0.92)
}

private enum HomeCareerColour {
    static func gradient(_ palette: [Color], progress: Double) -> Color {
        let colours = palette.reduce(into: [Color]()) { result, colour in
            if result.last != colour { result.append(colour) }
        }
        guard colours.count > 1 else { return colours.first ?? .gray }
        let slot = min(1, max(0, progress)) * Double(colours.count)
        let index = Int(slot.rounded())
        if index > 0, index < colours.count, abs(slot - Double(index)) < 0.35 {
            let fraction = (slot - Double(index) + 0.35) / 0.70
            return colours[index - 1].mix(with: colours[index], by: ease(fraction))
        }
        return colours[min(colours.count - 1, Int(slot))]
    }

    static func transition(from: Color, to: Color, began: Date, at date: Date) -> Color {
        let progress = min(1, max(0, date.timeIntervalSince(began) / 0.35))
        return from.mix(with: to, by: ease(progress))
    }

    private static func ease(_ progress: Double) -> Double {
        progress * progress * (3 - 2 * progress)
    }
}

private struct HomeTeamLogo: View {
    let id: String
    let media: HomeDriverMedia
    var fallbackSymbol = "car.side.fill"
    var isEngine = false

    var body: some View {
        if let asset = (isEngine ? media.engineLogos?[id] : nil) ?? media.teamLogos?[id], let logo = asset.image {
            Image(uiImage: logo).resizable().scaledToFit()
                .shadow(color: asset.glow?.opacity(0.60) ?? .clear, radius: 5)
                .accessibilityHidden(true)
        } else {
            Image(systemName: fallbackSymbol)
                .resizable().scaledToFit()
                .foregroundStyle(homeConstructorColour(id, media: media, isEngine: isEngine))
                .accessibilityHidden(true)
        }
    }
}

private struct HomeTeamCard: View {
    let team: HomeTeamArchive.Team
    let media: HomeDriverMedia
    let subtitle: String
    var rank: Int?
    var expanded = false
    var year: Int?
    var listEmphasis: CGFloat?
    var tintTransition: (from: Color, began: Date)?
    var isEngine = false

    var body: some View {
        let identity = team.identity(in: year)
        let title = year == nil ? team.name : identity.name
        let radius = listEmphasis.map { 16 + 10 * $0 } ?? (expanded ? 24 : 18)
        return Group {
            if let listEmphasis {
                directoryContent(identity: identity, title: title, emphasis: listEmphasis)
                    .frame(height: HomeDriverListSnap.cardHeight(emphasis: listEmphasis))
            } else {
                profileContent(identity: identity, title: title)
                    .padding(expanded ? 16 : 12)
                    .frame(minHeight: expanded ? 94 : 68)
            }
        }
        .background {
            let tint = homeConstructorColour(identity.id, media: media, isEngine: isEngine)
            if let tintTransition {
                SwiftUI.TimelineView(.animation) { timeline in
                    gradient(HomeCareerColour.transition(from: tintTransition.from, to: tint,
                                                     began: tintTransition.began, at: timeline.date), radius: radius)
                }
            } else {
                gradient(tint, radius: radius)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .modifier(HomeGlass(radius: radius))
        .contentShape(Rectangle())
    }

    private func gradient(_ colour: Color, radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(.linearGradient(colors: [.clear, colour.opacity(0.20)],
                                  startPoint: .center, endPoint: .trailing))
    }

    private func profileContent(identity: HomeTeamArchive.Identity, title: String) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                if let rank {
                    Text("P\(rank)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text(title)
                    .font(expanded ? .title2.weight(.semibold) : .headline)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            cardLogos(id: identity.id, width: expanded ? 72 : 45, height: expanded ? 50 : 35)
        }
    }

    private func directoryContent(identity: HomeTeamArchive.Identity, title: String, emphasis: CGFloat) -> some View {
        let eras = team.brandingHistory
        let showsSubtitle = eras.isEmpty || emphasis >= 0.45
        return VStack(spacing: 4) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if let rank {
                            Text("P\(rank)")
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                        Text(title)
                            .font(.system(size: 17 + 4 * emphasis, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    if showsSubtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                cardLogos(id: identity.id, width: 44 + 28 * emphasis, height: (eras.isEmpty ? 34 : 24) + 20 * emphasis)
            }
            if !eras.isEmpty {
                HStack(spacing: 4) {
                    ForEach(eras) { era in
                        VStack(spacing: 1) {
                            let ids = isEngine ? team.engineLogoIDs(in: era.start) : [era.identity.id]
                            HStack(spacing: 2) {
                                ForEach(ids, id: \.self) { id in
                                    HomeTeamLogo(id: id, media: media,
                                                fallbackSymbol: isEngine ? "engine.combustion" : "car.side.fill",
                                                isEngine: isEngine)
                                        .frame(maxWidth: (32 + 12 * emphasis) / CGFloat(ids.count))
                                }
                            }
                            .frame(height: 14 + 8 * emphasis)
                            Text(verbatim: era.period)
                                .font(.system(size: 9 + 2 * emphasis).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(era.identity.name), \(era.period)")
                    }
                }
            }
        }
        .padding(.horizontal, 12)
    }

    private func cardLogos(id: String, width: CGFloat, height: CGFloat) -> some View {
        let ids = isEngine ? team.engineLogoIDs(in: year) : [id]
        return HStack(spacing: 6) {
            ForEach(ids, id: \.self) { logo in
                HomeTeamLogo(id: logo, media: media,
                             fallbackSymbol: isEngine ? "engine.combustion" : "car.side.fill", isEngine: isEngine)
                    .frame(width: width, height: height)
            }
        }
    }
}

private struct HomeTeamDirectory: View {
    let serverURL: URL
    var isEngineDirectory = false
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @FocusState private var searching: Bool
    private var searchLayout = HomeDirectorySearchLayout()
    @State private var teamArchive: HomeTeamArchive?
    @State private var constructorArchive: HomeTeamArchive?
    @State private var driverArchive: HomeDriverArchive?
    @State private var media = HomeDriverMedia()
    @State private var failed = false
    @State private var query = ""
    @State private var year: Int?
    @State private var historical = false
    @State private var raceCategories: [String: RaceCategory] = [:]
    @State private var selectedRaceCategory: CategoryRow?
    @State private var queryBeforeCategory = ""
    @State private var directoryTopY: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var pages: [TeamPage] = []
    @State private var scrollPosition: CGFloat = 0
    @State private var categoryScrollPosition: CGFloat = 0

    private struct ListScope: Hashable {
        let year: Int
        let historical: Bool
        let query: String
        let categoryID: String?
    }

    private struct RaceCategory {
        let id: String
        let name: String
        let years: Set<Int>
    }

    private struct CategoryRow {
        let id: String
        let name: String
        var years: Set<Int> = []
        var teamCount = 0

        var title: String {
            if years.count == 1, let year = years.first { return "\(name) \(year)" }
            return name
        }
    }

    private enum DirectoryRow: Identifiable {
        case team(HomeTeamArchive.Team)
        case category(CategoryRow)

        var id: String {
            switch self {
            case .team(let team): "team:\(team.id)"
            case .category(let category): "race:\(category.id)"
            }
        }
    }

    private struct TeamPage: Identifiable {
        var id: String { (isEngine ? "engine:" : "team:") + team.id }
        let team: HomeTeamArchive.Team
        let year: Int?
        let isEngine: Bool
    }

    private var topFade: HomeListTopFade {
        HomeListTopFade(displayScale: displayScale, available: directoryTopY)
    }

    var body: some View {
        ZStack {
            VStack(spacing: 8) {
                HStack {
                    Button {
                        if selectedRaceCategory != nil {
                            searching = false
                            withAnimation(animation) {
                                selectedRaceCategory = nil
                                query = queryBeforeCategory
                            }
                        } else if historical {
                            withAnimation(animation) { historical = false }
                        } else { close() }
                    } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44)
                            .modifier(HomeGlass(radius: 22))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Retour")
                    Text(selectedRaceCategory?.title ?? directoryTitle)
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer()
                    if let teamArchive, !teamArchive.teams.isEmpty, selectedRaceCategory == nil { yearPicker(teamArchive) }
                }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY + 8 } action: { directoryTopY = $0 }
                .zIndex(1)
                if let teamArchive, !teamArchive.teams.isEmpty {
                    ZStack {
                        directory(teamArchive, category: nil)
                            .opacity(selectedRaceCategory == nil ? 1 : 0)
                            .allowsHitTesting(selectedRaceCategory == nil)
                            .accessibilityHidden(selectedRaceCategory != nil)
                        if let selectedRaceCategory {
                            directory(teamArchive, category: selectedRaceCategory)
                                .transition(.opacity)
                        }
                    }
                        .padding(.top, -topFade.overlap)
                        .overlay(alignment: .bottomLeading) {
                            footer
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
                        }
                } else if failed || (isEngineDirectory && teamArchive?.teams.isEmpty == true) {
                    ContentUnavailableView("Archives indisponibles", systemImage: "tray",
                                           description: Text("Ajoutez F1Teams.json aux ressources de Formulive."))
                } else {
                    ProgressView().frame(maxHeight: .infinity)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .accessibilityHidden(!pages.isEmpty)
            .allowsHitTesting(pages.isEmpty)

            if let teamArchive, let constructorArchive {
                ForEach(pages) { page in
                    let isTop = pages.last?.id == page.id
                    let pageArchive = page.isEngine ? teamArchive : constructorArchive
                    HomeTeamProfile(team: page.team, archive: pageArchive, drivers: driverArchive, media: media,
                                    serverURL: serverURL, initialYear: page.year,
                                    close: { withAnimation(animation) { _ = pages.popLast() } },
                                    openTeam: { id, year in openProfile(id, year: year, archive: pageArchive, isEngine: page.isEngine) },
                                    constructorArchive: page.isEngine ? constructorArchive : nil,
                                    openClient: { id, year in openProfile(id, year: year, archive: constructorArchive, isEngine: false) })
                        .opacity(isTop ? 1 : 0)
                        .allowsHitTesting(isTop)
                        .accessibilityHidden(!isTop)
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
        }
        .background(.black)
        .task {
            guard teamArchive == nil else { return }
            async let drivers = try? HomeDriverArchive.load()
            async let logos = HomeDriverMedia.load()
            do {
                let teams = try await HomeTeamArchive.load()
                let (driverData, artwork) = await (drivers, logos)
                guard !Task.isCancelled else { return }
                media = artwork
                driverArchive = driverData
                if !isEngineDirectory, let driverData {
                    raceCategories = categories(for: teams.teams, events: driverData.events)
                }
                constructorArchive = teams
                teamArchive = isEngineDirectory ? teams.engineArchive : teams
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private var animation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.24) }

    private var directoryTitle: String {
        if isEngineDirectory { return historical ? "Anciens motoristes" : "Motoristes" }
        return historical ? "Anciennes écuries" : "Écuries"
    }

    private var effectiveYear: Int? { filteredYear(query.trimmingCharacters(in: .whitespacesAndNewlines)) }

    private func filteredYear(_ text: String) -> Int? {
        text.count == 4 ? Int(text) ?? year : year
    }

    private func yearPicker(_ archive: HomeTeamArchive) -> some View {
        let years = Set(archive.teams.flatMap { $0.seasons.map(\.year) })
        let groups = Dictionary(grouping: years.sorted(by: >)) { $0 / 10 * 10 }
        return Menu {
            Button("Saison actuelle") { selectYear(nil) }
            ForEach(groups.keys.sorted(by: >), id: \.self) { decade in
                Menu("Années \(String(decade))") {
                    ForEach(groups[decade] ?? [], id: \.self) { year in
                        Button(String(year)) { selectYear(year) }
                    }
                }
            }
        } label: {
            Label(String(effectiveYear ?? archive.latestYear), systemImage: "chevron.down")
                .font(.subheadline.monospacedDigit())
                .padding(.horizontal, 14)
                .frame(height: 44)
                .modifier(HomeGlass(radius: 22))
        }
        .accessibilityLabel("Saison")
    }

    private func selectYear(_ year: Int?) {
        HomeHaptics.selection()
        withAnimation(animation) {
            self.year = year
            historical = false
            query = ""
        }
    }

    private func directory(_ archive: HomeTeamArchive, category: CategoryRow?) -> some View {
        let listQuery = category == nil && selectedRaceCategory != nil ? queryBeforeCategory : query
        let text = listQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let nameSearch = !text.isEmpty && !(text.count == 4 && Int(text) != nil)
        let effectiveYear = isEngineDirectory && nameSearch ? nil : filteredYear(text)
        let listYear = effectiveYear ?? archive.latestYear
        let searchesAll = nameSearch && effectiveYear == nil
        let driverTeams = nameSearch ? teamsMatchingDriver(text, year: effectiveYear, archive: archive) : []
        let fade = topFade
        let categoryID = category?.id
        let scope = ListScope(year: listYear, historical: historical, query: text, categoryID: categoryID)
        let matches = archive.teams.filter { team in
            let current = team.season(listYear) != nil
            let category = raceCategory(for: team, in: effectiveYear)
            let inScope = historical
                ? team.lastYear < archive.latestYear && (effectiveYear == nil || current)
                : searchesAll || current || (categoryID != nil && effectiveYear == nil)
            guard inScope, categoryID == nil || category?.id == categoryID else { return false }
            return !nameSearch || driverTeams.contains(team.id) || team.matches(text)
                || category?.name.localizedStandardContains(text) == true
        }.sorted { lhs, rhs in
            if isEngineDirectory {
                let left = lhs.season(listYear)?.races.reduce(0) { $0 + $1.points } ?? -Double.infinity
                let right = rhs.season(listYear)?.races.reduce(0) { $0 + $1.points } ?? -Double.infinity
                if left != right { return left > right }
            }
            let lhsRank = lhs.season(listYear)?.rank ?? Int.max
            let rhsRank = rhs.season(listYear)?.rank ?? Int.max
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            if historical || searchesAll, lhs.lastYear != rhs.lastYear { return lhs.lastYear > rhs.lastYear }
            return lhs.identity(in: listYear).name.localizedStandardCompare(rhs.identity(in: listYear).name) == .orderedAscending
        }
        let rows = category == nil ? directoryRows(matches, in: effectiveYear) : matches.map(DirectoryRow.team)
        let offset = category == nil ? scrollPosition : categoryScrollPosition
        let position = min(max(0, offset), CGFloat(max(0, rows.count - 1)))
        return GeometryReader { geometry in
            let available = max(0, geometry.size.height - fade.overlap - footerHeight)
            ScrollView {
                if rows.isEmpty {
                    ContentUnavailableView(isEngineDirectory ? "Aucun motoriste trouvé" : "Aucune écurie trouvée",
                                           systemImage: "magnifyingglass")
                } else {
                    LazyVStack(spacing: HomeDriverListSnap.cardSpacing) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            let emphasis = HomeDriverListSnap.emphasis(for: index, at: position)
                            directoryRow(row, archive: archive, year: listYear, selectedYear: effectiveYear,
                                         showPeriod: historical || searchesAll || category != nil,
                                         showsRank: !historical && category == nil, inCategory: category != nil,
                                         emphasis: emphasis)
                                .buttonStyle(HomePressStyle())
                                .modifier(fade)
                                .opacity(Double(0.80 + 0.20 * emphasis))
                        }
                    }
                    .padding(.bottom, max(12, available - HomeDriverListSnap.cardHeight(emphasis: 1)))
                }
            }
            .id(scope)
            .contentMargins(.top, fade.overlap, for: .scrollContent)
            .contentMargins(.bottom, footerHeight + geometry.safeAreaInsets.bottom, for: .scrollContent)
            .coordinateSpace(name: HomeListTopFade.space)
            .mask(alignment: .top) { fade.visibilityMask }
            .ignoresSafeArea(.container, edges: .bottom)
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .scrollTargetBehavior(HomeDriverListSnap(count: rows.count))
            .onScrollGeometryChange(for: CGFloat.self) {
                ($0.contentOffset.y + $0.contentInsets.top) / HomeCircuitListSnap.pitch
            } action: { previous, position in
                if category == nil { scrollPosition = position } else { categoryScrollPosition = position }
                if (category != nil || selectedRaceCategory == nil), previous.rounded() != position.rounded() {
                    HomeHaptics.tick()
                }
            }
            .onChange(of: scope) {
                if category == nil { scrollPosition = 0 } else { categoryScrollPosition = 0 }
            }
        }
    }

    private func categories(for teams: [HomeTeamArchive.Team], events: [HomeDriverArchive.GrandPrix]) -> [String: RaceCategory] {
        let eventsByID = Dictionary(uniqueKeysWithValues: events.map { ($0.id, $0) })
        return teams.reduce(into: [:]) { result, team in
            guard team.id != "bugatti" else { return }
            let starts = team.seasons.flatMap(\.races).filter { $0.starts > 0 }
            let rounds = starts.compactMap { eventsByID[$0.id] }
            guard rounds.count == starts.count, let first = rounds.first,
                  let id = first.grandPrixId, rounds.allSatisfy({ $0.grandPrixId == id }) else { return }
            result[team.id] = RaceCategory(id: id, name: id == "indianapolis" ? "Indianapolis" : first.name,
                                           years: Set(rounds.map(\.year)))
        }
    }

    private func raceCategory(for team: HomeTeamArchive.Team, in year: Int?) -> RaceCategory? {
        guard let category = raceCategories[team.id],
              year.map({ category.years.contains($0) }) != false else { return nil }
        return category
    }

    private func directoryRows(_ teams: [HomeTeamArchive.Team], in selectedYear: Int?) -> [DirectoryRow] {
        var yearsByCategory: [String: Set<Int>] = [:]
        for category in raceCategories.values {
            yearsByCategory[category.id, default: []].formUnion(category.years)
        }
        var categories: [String: CategoryRow] = [:]
        for team in teams {
            guard let category = raceCategory(for: team, in: selectedYear) else { continue }
            let years = selectedYear.map { Set([$0]) } ?? yearsByCategory[category.id] ?? category.years
            var row = categories[category.id] ?? CategoryRow(id: category.id, name: category.name, years: years)
            row.teamCount += 1
            categories[category.id] = row
        }
        var seen: Set<String> = []
        return teams.compactMap { team in
            guard let id = raceCategory(for: team, in: selectedYear)?.id,
                  let row = categories[id], row.teamCount > 1 else { return .team(team) }
            return seen.insert(id).inserted ? .category(row) : nil
        }
    }

    @ViewBuilder
    private func directoryRow(_ row: DirectoryRow, archive: HomeTeamArchive, year: Int,
                              selectedYear: Int?, showPeriod: Bool, showsRank: Bool, inCategory: Bool,
                              emphasis: CGFloat) -> some View {
        switch row {
        case .team(let team):
            let season = team.season(year)
            let pointsValue = isEngineDirectory ? season?.races.reduce(0) { $0 + $1.points } : season?.championshipPoints
            let points = pointsValue.map { "\($0.formatted()) pts" }
            let subtitle = [team.country, showPeriod ? team.period : points]
                .compactMap { $0 }.joined(separator: " · ")
            Button {
                searching = false
                let years = raceCategories[team.id]?.years
                let onlyYear = inCategory && years?.count == 1 ? years?.first : nil
                openProfile(team.id, year: selectedYear ?? onlyYear, archive: archive, isEngine: isEngineDirectory)
            } label: {
                HomeTeamCard(team: team, media: media, subtitle: subtitle,
                             rank: showsRank ? season?.rank : nil,
                             year: season?.year, listEmphasis: emphasis, isEngine: isEngineDirectory)
            }
        case .category(let category):
            Button {
                searching = false
                HomeHaptics.navigation()
                withAnimation(animation) {
                    queryBeforeCategory = query
                    categoryScrollPosition = 0
                    selectedRaceCategory = category
                    if Int(query.trimmingCharacters(in: .whitespacesAndNewlines)) == nil { query = "" }
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "flag.checkered")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(category.title)
                            .font(.system(size: 17 + 4 * emphasis, weight: .medium))
                            .lineLimit(2)
                        Text(category.teamCount == 1 ? "1 écurie" : "\(category.teamCount) écuries")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .frame(height: HomeDriverListSnap.cardHeight(emphasis: emphasis))
                .modifier(HomeGlass(radius: 16 + 10 * emphasis))
                .contentShape(Rectangle())
            }
        }
    }

    private func teamsMatchingDriver(_ query: String, year: Int?, archive: HomeTeamArchive) -> Set<String> {
        guard let driverArchive else { return [] }
        let driverIDs = Set(driverArchive.drivers.filter {
            $0.name.localizedStandardContains(query) || $0.fullName.localizedStandardContains(query)
        }.map(\.id))
        guard !driverIDs.isEmpty else { return [] }
        return Set(archive.teams.filter { team in
            team.seasons.contains { season in
                (year == nil || season.year == year) && season.races.contains { race in
                    race.driverIDs.contains { driverIDs.contains($0) }
                }
            }
        }.map(\.id))
    }

    private func openProfile(_ id: String, year: Int?, archive: HomeTeamArchive, isEngine: Bool) {
        guard let team = archive.team(for: id) else { return }
        let page = TeamPage(team: team, year: year, isEngine: isEngine)
        HomeHaptics.navigation()
        withAnimation(animation) {
            if let index = pages.firstIndex(where: { $0.id == page.id }) {
                pages = Array(pages.prefix(index + 1))
            } else {
                pages.append(page)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !searching, !historical, selectedRaceCategory == nil, effectiveYear == nil, query.isEmpty {
                Button {
                    HomeHaptics.selection()
                    withAnimation(animation) { historical = true }
                } label: {
                    Label(isEngineDirectory ? "Anciens motoristes" : "Anciennes écuries", systemImage: "clock.arrow.circlepath")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(height: 38)
                        .modifier(HomeGlass(radius: 19))
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Nom, pilote, pays, saison ou GP", text: $query)
                    .focused($searching)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit { searching = false }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Effacer la recherche")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(.black.opacity(0.72), in: Capsule())
            .modifier(HomeGlass(radius: 22))
        }
        .padding(.trailing, searchLayout.trailing)
        .padding(.bottom, searchLayout.bottomPadding)
    }
}

private struct HomeTeamProfile: View {
    typealias Team = HomeTeamArchive.Team
    typealias Record = HomeTeamArchive.Record

    let team: Team
    let archive: HomeTeamArchive
    let drivers: HomeDriverArchive?
    let media: HomeDriverMedia
    let serverURL: URL
    let close: () -> Void
    let openTeam: (String, Int?) -> Void
    let constructorArchive: HomeTeamArchive?
    let openClient: (String, Int?) -> Void
    private var isEngine: Bool { constructorArchive != nil }
    private var profileID: String { isEngine ? "engine:" + team.id : team.id }
    private var compareTitle: String { isEngine ? "Comparer les motoristes" : "Comparer les écuries" }
    private var rosterTitle: String { isEngine ? "Pilotes motorisés" : "Pilotes de l’écurie" }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.displayScale) private var displayScale
    @Environment(\.appBottomMenuBottomSpace) private var menuBottomSpace
    @AppStorage("formulive.team.opponents") private var savedOpponents = Data()
    @AppStorage("formulive.team.metrics") private var savedMetrics = Data()
    @AppStorage("formulive.team.dashboard.layouts") private var savedDashboardLayouts = Data()

    @State private var draft: [HomeDriverWidget]?
    @State private var confirmation: HomeDashboardConfirmationAction?
    @State private var interaction: HomeDashboardInteraction?
    @State private var tileFrames: [String: CGRect] = [:]
    @State private var gridFrame = CGRect.zero
    @State private var year: Int?
    @State private var enginePodiumPlaces: [Int: Int] = [:]
    @State private var graphMetric: HomeTeamMetric = .points
    @State private var cumulative = false
    @State private var compact = false
    @State private var panel: Panel?
    @State private var opponentQuery = ""
    @State private var debugComparisonOverridden = false
    @State private var debugLayoutOverridden = false
    @State private var chartWidths: [String: CGFloat] = [:]
    @State private var inspectedChart: String?
    @State private var inspectedKey: Int?
    @State private var inspectionExpiry: Date?
    @State private var inspectedResults: [String: [Int: String]] = [:]
    @State private var driverPath: [HomeDriverArchive.Driver] = []
    @State private var scrollProgress = 0.0
    @State private var tintTransition: (glow: Color, header: Color, began: Date)?

    private enum Panel: Equatable {
        case opponents, catalogue, roster, rank(HomeTeamMetric)
    }

    private struct RankedTeam: Identifiable {
        let id: String
        let name: String
        let value: Double
    }

    private static let chartMetrics: [HomeTeamMetric] = [
        .points, .championship, .modernPoints, .rank, .wins, .podiums, .poles, .retirements
    ]
    private static let defaultMetrics: [HomeTeamMetric] = [
        .titles, .seasons, .rank, .grandsPrix, .wins, .podiums, .poles, .fastestLaps, .starts,
        .points, .championship, .modernPoints, .retirements, .sprintWins, .laps
    ]

    init(team: Team, archive: HomeTeamArchive, drivers: HomeDriverArchive?, media: HomeDriverMedia,
         serverURL: URL, initialYear: Int?, close: @escaping () -> Void,
         openTeam: @escaping (String, Int?) -> Void, constructorArchive: HomeTeamArchive?,
         openClient: @escaping (String, Int?) -> Void) {
        self.team = team
        self.archive = archive
        self.drivers = drivers
        self.media = media
        self.serverURL = serverURL
        self.close = close
        self.openTeam = openTeam
        self.constructorArchive = constructorArchive
        self.openClient = openClient
        let requested = initialYear.flatMap { team.season($0)?.year }
        _year = State(initialValue: requested ?? (team.seasons.count == 1 ? team.seasons.first?.year : nil))
    }

    private var comparisonSelections: [String: [String]] {
        (try? JSONDecoder().decode([String: [String]].self, from: savedOpponents)) ?? [:]
    }

    private var preferenceIDs: [String] {
        guard team.identities != nil else { return [profileID] }
        var seen: Set<String> = [team.id]
        let aliases = team.seasons.reversed().map { team.identity(in: $0.year).id }.filter {
            seen.insert($0).inserted && archive.team(for: $0)?.id == team.id
        }
        return [profileID] + aliases.map { isEngine ? "engine:" + $0 : $0 }
    }

    private var opponents: [Team] {
        if homeDashboardDebugEnabled && !debugComparisonOverridden {
            if isEngine {
                let order = debugEngineOrder
                guard order.dropFirst().first?.id == team.id else { return [] }
                return Array(order.prefix(1)) + Array(order.dropFirst(2).prefix(1))
            }
            guard debugRank == 2 else { return [] }
            let latestYear = archive.latestYear
            return [1, 3].compactMap { rank in
                archive.teams.first { $0.id != team.id && $0.season(latestYear)?.rank == rank }
            }
        }
        let selections = comparisonSelections
        let storedIDs = preferenceIDs.lazy.compactMap { selections[$0] }.first ?? []
        var seen: Set<String> = [team.id]
        let valid = storedIDs.compactMap { archive.team(for: $0) }.filter {
            seen.insert($0.id).inserted
        }
        return Array(valid.prefix(2))
    }

    private var debugRank: Int? {
        if isEngine { return debugEngineOrder.firstIndex(where: { $0.id == team.id }).map { $0 + 1 } }
        return team.season(archive.latestYear)?.rank
    }

    private var debugEngineOrder: [Team] {
        let year = archive.latestYear
        let scored = archive.teams.compactMap { candidate -> (team: Team, points: Double)? in
            guard let season = candidate.season(year) else { return nil }
            return (candidate, season.races.reduce(0) { $0 + $1.points })
        }
        return scored.sorted { $0.points == $1.points ? $0.team.id < $1.team.id : $0.points > $1.points }
            .map { $0.team }
    }

    private var supportedMetrics: [HomeTeamMetric] {
        HomeTeamMetric.allCases.filter { metric in
            isEngine ? ![.titles, .rank, .championship].contains(metric) : metric != .clientCount
        }
    }

    private var metricsByTeam: [String: [HomeTeamMetric]] {
        (try? JSONDecoder().decode([String: [HomeTeamMetric]].self, from: savedMetrics)) ?? [:]
    }

    private var visibleMetrics: [HomeTeamMetric] {
        let metrics = metricsByTeam
        return preferenceIDs.lazy.compactMap { metrics[$0] }.first ?? Self.defaultMetrics
    }

    private var comparisonYears: Set<Int>? {
        year.map { Set([$0]) }
    }

    private var mainColour: Color { colour(of: team, in: year) }

    private func glow(in year: Int?) -> Color {
        if let year { return colour(of: team, in: year) }
        let palette = team.brandingHistory.map { colour(of: team, in: $0.start) }
        return palette.isEmpty ? colour(of: team, in: nil) : HomeCareerColour.gradient(palette, progress: scrollProgress)
    }

    private func colour(of candidate: Team, in year: Int?) -> Color {
        homeConstructorColour(candidate.identity(in: year).id, media: media, isEngine: isEngine)
    }
    private var animation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.23) }

    var body: some View {
        ZStack {
            profile
                .allowsHitTesting(driverPath.isEmpty && panel == nil && confirmation == nil)
                .accessibilityHidden(!driverPath.isEmpty || panel != nil || confirmation != nil)

            if let confirmation {
                HomeDashboardConfirmation(action: confirmation, singleTitle: isEngine ? "Pour ce motoriste" : "Pour cette écurie",
                                          targetName: team.name, save: saveTeamLayout,
                                          quit: finishEditing, resume: { self.confirmation = nil })
                    .transition(.identity)
                    .zIndex(3)
            }

            if let panel {
                HomeDriverMetricSheet(close: { self.panel = nil }) { drag, scroll, atTop, _ in
                    panelContents(panel, drag: drag, scroll: scroll, atTop: atTop)
                }
                .transition(.identity)
                .allowsHitTesting(driverPath.isEmpty)
                .accessibilityHidden(!driverPath.isEmpty)
                .zIndex(1)
            }

            if let drivers {
                ForEach(driverPath) { driver in
                    let isTop = driverPath.last?.id == driver.id
                    HomeDriverProfile(driver: driver, archive: drivers, serverURL: serverURL, media: media,
                                      initialYear: year, close: closeDriver, openDriver: openDriver)
                        .opacity(isTop ? 1 : 0)
                        .allowsHitTesting(isTop)
                        .accessibilityHidden(!isTop)
                        .transition(.opacity)
                        .zIndex(2)
                }
            }
        }
        .background(.black)
        .task(id: isEngine ? team.id : nil) {
            guard isEngine else { return }
            let pointsByYear = archive.teams.flatMap { supplier in
                supplier.seasons.map { season in
                    (year: season.year, supplier: supplier.id, points: season.races.reduce(0.0) { $0 + $1.points })
                }
            }
            let seasons = Dictionary(grouping: pointsByYear) { $0.year }
            enginePodiumPlaces = seasons.compactMapValues { scores in
                guard let points = scores.first(where: { $0.supplier == team.id })?.points, points > 0 else { return nil }
                let rank = 1 + scores.filter { $0.points > points + 0.000000001 }.count
                return rank <= 3 ? rank : nil
            }
        }
        .onChange(of: year) { previous, _ in
            clearInspection()
            guard !reduceMotion else { tintTransition = nil; return }
            let now = Date.now
            let oldGlow = glow(in: previous)
            let oldHeader = colour(of: team, in: previous)
            if let tintTransition {
                self.tintTransition = (
                    HomeCareerColour.transition(from: tintTransition.glow, to: oldGlow, began: tintTransition.began, at: now),
                    HomeCareerColour.transition(from: tintTransition.header, to: oldHeader, began: tintTransition.began, at: now),
                    now
                )
            } else {
                tintTransition = (oldGlow, oldHeader, now)
            }
        }
        .task(id: tintTransition?.began) {
            guard let began = tintTransition?.began else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            if !Task.isCancelled, tintTransition?.began == began { tintTransition = nil }
        }
        .onChange(of: graphMetric) { clearInspection() }
        .task(id: year) {
            guard !isEngine, let year, let season = team.season(year) else { return }
            let ids = Set(season.races.flatMap(\.driverIDs))
            await loadInspectionResults(for: ids.sorted())
        }
        .task(id: inspectionExpiry) {
            guard let deadline = inspectionExpiry else { return }
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return }
            guard !Task.isCancelled, inspectionExpiry == deadline else { return }
            withAnimation(animation) { clearInspection() }
        }
    }

    private var grandPrixCounts: [Int: Int] {
        if let drivers { return drivers.grandsPrixPerYear }
        var idsBySeason: [Int: Set<Int>] = [:]
        for constructor in archive.teams {
            for season in constructor.seasons {
                let ids = season.races.map(\.id)
                idsBySeason[season.year, default: []].formUnion(ids)
            }
        }
        return idsBySeason.mapValues { $0.count }
    }

    private var profile: some View {
        let selected = year.flatMap { team.season($0) }
        let timeline = team.seasons.map { season in
            HomeDriverCareerTimeline.SeasonMarker(year: season.year,
                constructors: isEngine ? team.engineLogoIDs(in: season.year) : [team.identity(in: season.year).id],
                championshipPosition: isEngine ? enginePodiumPlaces[season.year] : (season.champion ? 1 : season.rank))
        }
        let affiliation = compact ? nil : team.aliases?.joined(separator: ", ")
        let subtitle = [team.country, compact ? nil : team.period, affiliation]
            .compactMap { $0 }.joined(separator: " · ")
        return VStack(spacing: 8) {
            HStack {
                control("chevron.left", label: isEngine ? "Retour aux motoristes" : "Retour aux écuries") {
                    if draft == nil { close() } else { confirmation = .cancel }
                }
                Text(isEngine ? "Motoristes" : "Écuries").font(.headline)
                    .lineLimit(1).minimumScaleFactor(0.68)
                Spacer(minLength: 0)
                teamDashboardControls
            }
            HomeTeamCard(team: team, media: media, subtitle: subtitle,
                         rank: selected?.rank, expanded: !compact, year: year,
                         tintTransition: tintTransition.map { ($0.header, $0.began) }, isEngine: isEngine)
            if !opponents.isEmpty {
                HStack(spacing: 10) {
                    ForEach([team] + opponents) { candidate in
                        Label {
                            Text(year.map { candidate.identity(in: $0).name } ?? candidate.name)
                                .lineLimit(1).minimumScaleFactor(0.65)
                        } icon: {
                            comparisonDot(candidate)
                        }
                    }
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .modifier(HomeGlass(radius: 15))
            }
            HomeDriverCareerTimeline(markers: timeline, grandsPrix: grandPrixCounts, media: media,
                                    isEngine: isEngine, selection: $year)
                .zIndex(1)
            statistics
                .padding(.top, -fade.height)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.black)
    }

    private var fade: HomeDriverProfileScrollFade { .init(displayScale: displayScale) }

    private func control(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        let size: CGFloat = draft == nil || symbol == "chevron.left" ? 44 : 36
        return Button(action: action) {
            Image(systemName: symbol).frame(width: size, height: size).modifier(HomeGlass(radius: size / 2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var statistics: some View {
        let years = comparisonYears
        let summary = team.record(years: year.map { Set([$0]) })
        let widgets = draft ?? teamLayout
        let editing = draft != nil
        return GeometryReader { geometry in
            ScrollView {
                HomeDriverDashboardLayout(gap: tileGap) {
                    ForEach(widgets, id: \.key) { widget in
                        editableTeamTile(widget, summary: summary, years: years)
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    let moved = abs(gridFrame.minY - frame.minY) > 0.5
                    gridFrame = frame
                    if moved, let interaction, !interaction.resizing { moveTeamWidget(interaction) }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 6)
                .background(alignment: .topLeading) {
                    HomeDashboardTouchBridge(
                        holdDuration: editing ? 0.5 : 1,
                        classify: { point in
                            HomeDashboardPlacement.classify(point, editing: editing, cards: widgets,
                                                            frames: tileFrames, grid: gridFrame)
                        },
                        begin: beginTeamGesture,
                        move: { _, translation in updateTeamGesture(translation: translation) },
                        end: endTeamGesture
                    )
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                }
                if widgets.isEmpty {
                    Button("Ajouter une bulle", systemImage: "plus") {
                        openMetricSettings()
                        panel = .catalogue
                    }
                    .buttonStyle(.plain)
                    .padding(12)
                }
            }
            .contentMargins(.top, fade.height, for: .scrollContent)
            .contentMargins(.bottom, max(28, menuBottomSpace + 16), for: .scrollContent)
            .coordinateSpace(name: HomeDriverProfileScrollFade.space)
            .overlay(alignment: .top) { fade }
            .overlay(alignment: .topLeading) {
                if let interaction {
                    HomeDashboardDragPreview(active: interaction, frame: tileFrames[interaction.widget.key],
                                             origin: geometry.frame(in: .global).origin) {
                        teamTileContent(interaction.widget, summary: summary, years: years, interactive: false)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: Double.self) { geometry in
                let offset = geometry.contentOffset.y + geometry.contentInsets.top
                let range = geometry.contentSize.height + geometry.contentInsets.top
                    + geometry.contentInsets.bottom - geometry.containerSize.height
                let progress = min(1, max(0, offset / max(1, range)))
                return Double((progress * 512).rounded() / 512)
            } action: { _, progress in
                if year == nil, team.identities != nil { scrollProgress = progress }
            }
        }
    }

    private let tileGap: CGFloat = 12

    private static let extraCharts: [HomeTeamMetric] = [
        .wins, .podiums, .poles, .fastestLaps, .retirements, .finishRate,
        .starts, .winRate, .pointsPerRace, .laps, .modernPoints
    ]

    private func fixedChartMetric(_ widget: HomeDriverWidget) -> HomeTeamMetric? {
        let prefix = "team:graph:"
        guard widget.id.hasPrefix(prefix) else { return nil }
        return HomeTeamMetric(rawValue: String(widget.id.dropFirst(prefix.count)))
    }

    private var teamCatalogue: [HomeDriverWidget] {
        [HomeDriverWidget(id: "team:graph", width: 6)]
            + Self.extraCharts.map { HomeDriverWidget(id: "team:graph:" + $0.rawValue, width: 3) }
            + supportedMetrics.map { HomeDriverWidget(id: "team:metric:" + $0.rawValue, width: $0.span) }
            + ["team:circuit", "team:roster", "team:affiliations"].map { HomeDriverWidget(id: $0, width: 6) }
    }

    private var savedLayouts: [String: [HomeDriverWidget]] {
        (try? JSONDecoder().decode([String: [HomeDriverWidget]].self, from: savedDashboardLayouts)) ?? [:]
    }

    private var teamLayout: [HomeDriverWidget] {
        let known = Set(teamCatalogue.map(\.id))
        if !homeDashboardDebugEnabled || debugLayoutOverridden,
           let layout = savedLayouts[profileID] ?? savedLayouts[layoutGroup] {
            return layout.filter { known.contains($0.id) }
        }
        if homeDashboardDebugEnabled {
            var random = HomeDashboardDebugRandom(id: team.id)
            let tiles = teamCatalogue.filter { $0.id != "team:graph" }
            return Array(teamCatalogue.prefix(1)) + random.tiles(tiles, rank: debugRank).map { widget in
                var tile = widget
                tile.width = random.span(minimum: HomeDriverWidget.minimumWidth(widget.id))
                tile.height = Int.random(in: HomeDriverWidget.minimumHeight(widget.id)...4, using: &random)
                return tile
            }
        }
        return defaultTeamLayout
    }

    private var defaultTeamLayout: [HomeDriverWidget] {
        if isEngine {
            let stats: [(HomeTeamMetric, Int)] = [
                (.wins, 2), (.podiums, 2), (.poles, 2),
                (.grandsPrix, 3), (.points, 3),
                (.pointsPerRace, 3), (.finishRate, 3)
            ]
            return [HomeDriverWidget(id: "team:graph", width: 6)]
                + stats.map { metric, span in HomeDriverWidget(id: "team:metric:" + metric.rawValue, width: span) }
                + [HomeDriverWidget(id: "team:affiliations", width: 6)]
        }
        return teamCatalogue.filter { widget in
            if let metric = teamMetric(widget) { return visibleMetrics.contains(metric) }
            return fixedChartMetric(widget) == nil
        }
    }

    private var layoutGroup: String { isEngine ? "all:engines" : "all:teams" }

    private func teamMetric(_ widget: HomeDriverWidget) -> HomeTeamMetric? {
        let prefix = "team:metric:"
        guard widget.id.hasPrefix(prefix) else { return nil }
        return HomeTeamMetric(rawValue: String(widget.id.dropFirst(prefix.count)))
    }

    private func teamWidgetTitle(_ widget: HomeDriverWidget) -> String {
        if let metric = teamMetric(widget) { return metric.rawValue }
        if let metric = fixedChartMetric(widget) { return "Graphique · " + metric.rawValue }
        switch widget.id {
        case "team:graph": return "Graphique de l’évolution"
        case "team:circuit": return "Meilleur circuit"
        case "team:roster": return rosterTitle
        default: return isEngine ? "Écuries équipées" : "Motoristes"
        }
    }

    private func openMetricSettings() {
        guard draft == nil else { return }
        HomeHaptics.selection()
        panel = nil
        clearInspection()
        withAnimation(dashboardAnimation) { draft = teamLayout }
    }

    private var dashboardAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86)
    }

    private func saveTeamLayout(forAll: Bool) {
        guard let draft else { return }
        var layouts = savedLayouts
        if forAll {
            for key in Array(layouts.keys) where !key.hasPrefix("all:") && key.hasPrefix("engine:") == isEngine {
                layouts[key] = nil
            }
            layouts[layoutGroup] = draft
        } else {
            layouts[profileID] = draft
        }
        guard let data = try? JSONEncoder().encode(layouts) else { return }
        savedDashboardLayouts = data
        debugLayoutOverridden = homeDashboardDebugEnabled
        finishEditing()
    }

    private func finishEditing() {
        withAnimation(dashboardAnimation) {
            interaction = nil
            draft = nil
            confirmation = nil
        }
    }

    private var teamDashboardControls: some View {
        HStack(spacing: 5) {
            control("person.2", label: compareTitle) {
                opponentQuery = ""
                panel = .opponents
            }
            if draft != nil {
                HomeDashboardAutofitButton(action: fitTeamDashboard)
                control("xmark", label: "Annuler les modifications") { confirmation = .cancel }
                control("plus", label: "Ajouter une bulle") { panel = .catalogue }
                control("checkmark", label: "Enregistrer la disposition") { confirmation = .save }
            } else {
                control("slider.horizontal.3", label: "Personnaliser les statistiques", action: openMetricSettings)
            }
        }
    }

    @ViewBuilder
    private func teamTileContent(_ widget: HomeDriverWidget, summary: Record, years: Set<Int>?,
                                 interactive: Bool = true) -> some View {
        let height = HomeDashboardPlacement.height(widget.heightUnits)
        if let metric = teamMetric(widget) {
            metricCard(metric, years: years, minimumHeight: height, span: widget.span, heightUnits: widget.heightUnits)
        } else if let metric = fixedChartMetric(widget) {
            informationCard(teamWidgetTitle(widget), symbol: "chart.xyaxis.line", minimumHeight: height) {
                chart(id: widget.key, years: years, fixedMetric: metric, fullWidth: widget.span == 6,
                      height: max(92, height - 56), interactive: interactive && draft == nil)
            }
        } else {
            switch widget.id {
            case "team:graph":
                if widget.span == 6 && interactive && draft == nil {
                    chart(id: widget.key, years: years, fullWidth: true, height: max(138, height - 48))
                        .modifier(HomeDriverProfileScrollBlur(height: fade.height))
                } else {
                    informationCard(teamWidgetTitle(widget), symbol: "chart.xyaxis.line", minimumHeight: height) {
                        chart(id: widget.key, years: years, fullWidth: widget.span == 6, height: max(92, height - 65),
                              interactive: interactive && draft == nil)
                    }
                }
            case "team:circuit":
                circuitCard(summary, minimumHeight: height, showUnavailable: true)
            case "team:roster":
                rosterCard(summary, minimumHeight: height, showUnavailable: true)
            default:
                if isEngine { clientCard(summary, minimumHeight: height, showUnavailable: true) }
                else { engineCard(summary, minimumHeight: height, showUnavailable: true) }
            }
        }
    }

    private func editableTeamTile(_ widget: HomeDriverWidget, summary: Record, years: Set<Int>?) -> some View {
        let editing = draft != nil
        let floating = interaction?.widget.key == widget.key && interaction?.resizing == false
        let busy = interaction != nil
        return teamTileContent(widget, summary: summary, years: years)
            .allowsHitTesting(!editing)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .opacity(floating ? 0 : 1)
            .overlay {
                if floating {
                    RoundedRectangle(cornerRadius: 19)
                        .strokeBorder(.gray.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                }
            }
            .overlay(alignment: .topLeading) {
                if editing && !busy {
                    Button {
                        withAnimation(dashboardAnimation) { draft?.removeAll { $0.key == widget.key } }
                    } label: {
                        HomeDashboardEditHandle(symbol: "minus")
                    }
                    .buttonStyle(.plain)
                    .offset(x: -12, y: -25)
                    .accessibilityLabel("Retirer \(teamWidgetTitle(widget))")
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if editing && !busy {
                    HomeDashboardEditHandle(symbol: "arrow.up.left.and.arrow.down.right")
                        .offset(x: tileFrames[widget.key].map { HomeDashboardPlacement.resizeOffset(for: $0, grid: gridFrame) } ?? -16, y: 12)
                        .allowsHitTesting(false)
                        .accessibilityLabel("Redimensionner \(teamWidgetTitle(widget))")
                        .accessibilityAction(named: Text("Agrandir")) { adjustTeamWidget(widget, by: 1) }
                        .accessibilityAction(named: Text("Réduire")) { adjustTeamWidget(widget, by: -1) }
                        .accessibilityAction(named: Text("Monter")) { shiftTeamWidget(widget, by: -1) }
                        .accessibilityAction(named: Text("Descendre")) { shiftTeamWidget(widget, by: 1) }
                        .transition(.opacity)
                }
            }
            .modifier(HomeDashboardEnterEditing(enabled: !editing, enter: openMetricSettings))
            .onGeometryChange(for: CGRect?.self) {
                floating ? nil : $0.frame(in: .global)
            } action: { frame in tileFrames[widget.key] = frame }
            .onGeometryChange(for: Bool.self) { proxy in
                widget.id == "team:graph" && proxy.frame(in: .named(HomeDriverProfileScrollFade.space)).maxY < fade.height
            } action: { past in
                guard widget.id == "team:graph", draft == nil else { return }
                withAnimation(animation) { compact = past }
            }
            .transition(.opacity)
            .layoutValue(key: HomeDriverDashboardSlot.self, value: .init(
                span: dynamicType.isAccessibilitySize && !editing ? 6 : widget.span,
                anchor: dynamicType.isAccessibilitySize && !editing ? nil : widget.anchor,
                priority: interaction?.widget.key == widget.key,
                closesGapBelow: widget.id == "team:graph" && widget.span == 6 && !editing))
    }

    private func fitTeamDashboard() {
        guard let draft, interaction == nil else { return }
        let fitted = HomeDashboardPlacement.autofit(draft, frames: tileFrames, grid: gridFrame, gap: tileGap)
        HomeHaptics.selection()
        withAnimation(dashboardAnimation) { self.draft = fitted }
    }

    private func beginTeamGesture(at point: CGPoint, resizing: Bool) {
        if draft == nil { openMetricSettings() }
        guard let draft, let active = HomeDashboardPlacement.begin(at: point, resizing: resizing,
                  cards: draft, frames: tileFrames, grid: gridFrame, gap: tileGap) else { return }
        HomeHaptics.selection()
        withAnimation(dashboardAnimation) {
            interaction = active
            self.draft = active.placement(for: active.widget)
        }
    }

    private func updateTeamGesture(translation: CGSize) {
        guard var active = interaction else { return }
        active.translation = translation
        interaction = active
        if active.resizing {
            guard let revised = active.resized(in: gridFrame.width, gap: tileGap),
                  let current = draft?.first(where: { $0.key == revised.key }),
                  current.span != revised.span || current.heightUnits != revised.heightUnits else { return }
            HomeHaptics.selection()
            withAnimation(dashboardAnimation) { draft = active.placement(for: revised) }
        } else {
            moveTeamWidget(active)
        }
    }

    private func moveTeamWidget(_ active: HomeDashboardInteraction) {
        guard let updated = active.moved(in: gridFrame, gap: tileGap) else { return }
        withAnimation(dashboardAnimation) {
            interaction = updated
            draft = updated.placement(for: updated.widget)
        }
    }

    private func endTeamGesture(at _: CGPoint, cancelled: Bool) {
        guard let active = interaction else { return }
        withAnimation(dashboardAnimation) {
            if cancelled { draft = active.initialDraft }
            else {
                if !active.resizing { moveTeamWidget(active) }
                if let draft { self.draft = HomeDashboardPlacement.commit(draft, preferred: active.widget.key) }
            }
            interaction = nil
        }
    }

    private func adjustTeamWidget(_ widget: HomeDriverWidget, by delta: Int) {
        guard let index = draft?.firstIndex(where: { $0.key == widget.key }) else { return }
        withAnimation(dashboardAnimation) { draft?[index] = HomeDashboardPlacement.adjust(widget, by: delta) }
    }

    private func shiftTeamWidget(_ widget: HomeDriverWidget, by delta: Int) {
        guard let draft else { return }
        withAnimation(dashboardAnimation) { self.draft = HomeDashboardPlacement.shift(draft, key: widget.key, by: delta) }
    }

    @ViewBuilder
    private func circuitCard(_ summary: Record, minimumHeight: CGFloat = 0, showUnavailable: Bool = false) -> some View {
        if let best = bestCircuit(summary) {
            informationCard("Meilleur circuit", symbol: "flag.checkered", minimumHeight: minimumHeight) {
                Text(best.name).font(.headline)
                LabeledContent("Victoires", value: best.wins.formatted())
                LabeledContent("Podiums", value: best.podiums.formatted())
                LabeledContent("Points marqués", value: best.points.formatted())
            }
        } else if homeDashboardDebugEnabled || showUnavailable {
            unavailableCard("Meilleur circuit", symbol: "flag.checkered", minimumHeight: minimumHeight)
        }
    }

    @ViewBuilder
    private func rosterCard(_ summary: Record, minimumHeight: CGFloat = 0, showUnavailable: Bool = false) -> some View {
        let roster = summary.drivers
        let active = activeRosterIDs
        let hasHistory = team.seasons.contains { $0.races.contains { !$0.driverIDs.isEmpty } }
        let current = rosterDrivers(roster.filter { active.contains($0.key) })
        if hasHistory, drivers != nil {
            Button { if draft == nil { panel = .roster } } label: {
                informationCard(rosterTitle, symbol: "person.2", minimumHeight: minimumHeight) {
                    if current.isEmpty {
                        Text("Voir les anciens pilotes").font(.subheadline)
                    }
                    ForEach(current) { driver in
                        rosterRow(driver, count: roster[driver.id, default: 0], active: true)
                    }
                }
            }
            .buttonStyle(.plain)
        } else if homeDashboardDebugEnabled || showUnavailable {
            unavailableCard(rosterTitle, symbol: "person.2", minimumHeight: minimumHeight)
        }
    }

    private var activeRosterIDs: Set<String> {
        Set(team.season(year ?? archive.latestYear)?.races.last?.driverIDs ?? [])
    }

    private func rosterDrivers(_ counts: [String: Int]) -> [HomeDriverArchive.Driver] {
        (drivers?.drivers ?? []).filter { counts[$0.id] != nil }.sorted { lhs, rhs in
            let left = counts[lhs.id, default: 0]
            let right = counts[rhs.id, default: 0]
            return left == right ? lhs.name < rhs.name : left > right
        }
    }

    private func rosterRow(_ driver: HomeDriverArchive.Driver, count: Int, active: Bool) -> some View {
        HStack {
            Text(driver.name).fontWeight(active ? .bold : .regular)
            Spacer(minLength: 6)
            Text("\(count) GP").monospacedDigit().foregroundStyle(.secondary)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
        }
        .frame(minHeight: 34)
        .contentShape(Rectangle())
    }

    private var rosterDetails: some View {
        let counts = team.record(years: nil).drivers
        let active = activeRosterIDs
        let names = rosterDrivers(counts)
        let ordered = names.filter { active.contains($0.id) } + names.filter { !active.contains($0.id) }
        return ForEach(ordered) { driver in
            Button { openDriver(driver.id) } label: {
                rosterRow(driver, count: counts[driver.id, default: 0], active: active.contains(driver.id))
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func engineCard(_ summary: Record, minimumHeight: CGFloat = 0, showUnavailable: Bool = false) -> some View {
        let engines = summary.engines
        if !engines.isEmpty {
            informationCard("Motoristes", symbol: "gearshape", minimumHeight: minimumHeight) {
                Text(engines.joined(separator: " · "))
            }
        } else if homeDashboardDebugEnabled || showUnavailable {
            unavailableCard("Motoristes", symbol: "gearshape", minimumHeight: minimumHeight)
        }
    }

    private func unavailableCard(_ title: String, symbol: String, minimumHeight: CGFloat) -> some View {
        informationCard(title, symbol: symbol, minimumHeight: minimumHeight) {
            Text("Données indisponibles").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func clientCard(_ summary: Record, minimumHeight: CGFloat = 0, showUnavailable: Bool = false) -> some View {
        if let constructorArchive {
            let starts = summary.clientStarts
            let clients = constructorArchive.teams.filter { starts[$0.id] != nil }.sorted { lhs, rhs in
                let left = starts[lhs.id, default: 0]
                let right = starts[rhs.id, default: 0]
                return left == right ? lhs.name < rhs.name : left > right
            }
            if !clients.isEmpty {
                informationCard("Écuries équipées", symbol: "car.side", minimumHeight: minimumHeight) {
                    ForEach(clients) { client in
                        let identity = client.identity(in: year)
                        Button { if draft == nil { openClient(client.id, year) } } label: {
                            HStack {
                                HomeTeamLogo(id: identity.id, media: media).frame(width: 24, height: 16)
                                Text(year == nil ? client.name : identity.name)
                                Spacer()
                                Text("\(starts[client.id, default: 0]) GP").foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                            }
                            .frame(minHeight: 34)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else if homeDashboardDebugEnabled || showUnavailable {
                unavailableCard("Écuries équipées", symbol: "car.side", minimumHeight: minimumHeight)
            }
        }
    }

    private struct ChartAxis {
        let labels: [String]
        let keys: [Int]
        let year: Int?
    }

    private func chartAxis(candidates: [Team], years: Set<Int>?) -> ChartAxis {
        if let year {
            guard years?.contains(year) != false else { return ChartAxis(labels: [], keys: [], year: year) }
            var raceIDs: Set<Int> = []
            for candidate in candidates {
                guard let season = candidate.season(year) else { continue }
                raceIDs.formUnion(season.races.map(\.id))
            }
            let calendar: [HomeDriverArchive.GrandPrix] = drivers?.events ?? []
            var roundsByID: [Int: HomeDriverArchive.GrandPrix] = [:]
            for event in calendar where event.year == year { roundsByID[event.id] = event }
            let keys = raceIDs.sorted { lhs, rhs in
                let left = roundsByID[lhs]?.round ?? lhs
                let right = roundsByID[rhs]?.round ?? rhs
                return left == right ? lhs < rhs : left < right
            }
            let labels = keys.map { roundsByID[$0]?.flag ?? "🏁" }
            return ChartAxis(labels: labels, keys: keys, year: year)
        }

        var seasonYears: Set<Int> = years ?? []
        if years == nil {
            for candidate in candidates { seasonYears.formUnion(candidate.years) }
        }
        let keys = seasonYears.sorted()
        return ChartAxis(labels: keys.map { String($0) }, keys: keys, year: nil)
    }

    private func chartValues(for candidate: Team, axis: ChartAxis, metric: HomeTeamMetric, cumulative: Bool) -> [Double?] {
        let values: [Double?]
        if let year = axis.year {
            let races: [HomeTeamArchive.Race] = candidate.season(year)?.races ?? []
            let byID = Dictionary(uniqueKeysWithValues: races.map { ($0.id, $0) })
            values = axis.keys.map { id in byID[id].flatMap { metric.raceValue($0) } }
        } else {
            values = axis.keys.map { year in
                metric.value(candidate.record(years: Set([year])))
            }
        }
        guard axis.year != nil, cumulative else { return values }
        var sum = 0.0
        return values.map { value -> Double? in
            guard let value else { return nil }
            sum += value
            return sum
        }
    }

    private var isPointsGraph: Bool { graphMetric == .points || graphMetric == .modernPoints }

    private func chart(id: String, years: Set<Int>?, fixedMetric: HomeTeamMetric? = nil,
                       fullWidth: Bool, height: CGFloat, interactive: Bool = true) -> some View {
        let metric = fixedMetric ?? graphMetric
        let cumulative = fixedMetric == nil && self.cumulative && isPointsGraph
        let rivals: [Team] = opponents
        let axis = chartAxis(candidates: [team] + rivals, years: years)
        let values = chartValues(for: team, axis: axis, metric: metric, cumulative: cumulative)
        let primary: [HomeDriverDashboardGraph.Sample] = axis.keys.indices.map { index in
            HomeDriverDashboardGraph.Sample(label: axis.labels[index], value: values[index],
                                            colour: colour(of: team, in: axis.year ?? axis.keys[index]))
        }
        let compared: [HomeDriverDashboardGraph.Series] = rivals.map { candidate in
            let styles = axis.keys.map { key in
                HomeDriverVersusStyle(colour: colour(of: candidate, in: axis.year ?? key))
            }
            return HomeDriverDashboardGraph.Series(id: candidate.id, colour: colour(of: candidate, in: axis.year),
                                                  values: chartValues(for: candidate, axis: axis, metric: metric, cumulative: cumulative), styles: styles)
        }
        let index = inspectedChart == id ? inspectedKey.flatMap { axis.keys.firstIndex(of: $0) } : nil
        return VStack(alignment: .leading, spacing: 8) {
            if fixedMetric == nil { chartControls(compact: !fullWidth) }
            HomeDriverDashboardGraph(samples: primary, colour: mainColour, opponents: compared,
                                     lowerIsBetter: metric == .rank || metric == .retirements, byGrandPrix: year != nil,
                                     primaryID: team.id,
                                     noDataMessage: years?.isEmpty == true ? "Aucune saison commune" : "Données indisponibles",
                                     selectedIndex: interactive ? index : nil, fullWidth: fullWidth, percentages: metric.isRate)
                .frame(height: height)
                .contentShape(Rectangle())
                .modifier(HomeChartInspectionGesture(update: { if interactive && draft == nil { inspect(at: $0, id: id, axis: axis, fullWidth: fullWidth) } }, finish: {
                    if inspectedChart == id { inspectionExpiry = .now.addingTimeInterval(2) }
                }))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if interactive { chartWidths[id] = $0 } }
                .overlay(alignment: .topTrailing) {
                    if interactive, let index {
                        chartInspection(key: axis.keys[index], value: values[index], raceYear: axis.year, metric: metric)
                            .padding(.trailing, HomeProfileChartAxis.ordinateWidth)
                            .transition(.opacity)
                    }
                }
        }
    }

    private func chartControls(compact: Bool) -> some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(Self.chartMetrics.filter { supportedMetrics.contains($0) }) { metric in
                    Button(metric.rawValue) { graphMetric = metric }
                }
            } label: {
                Label(graphMetric.rawValue, systemImage: "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
            if isPointsGraph {
                chartToggle("Ajusté", icon: "slider.horizontal.3", selected: graphMetric == .modernPoints,
                            compact: compact) {
                    graphMetric = graphMetric == .modernPoints ? .points : .modernPoints
                }
                .accessibilityHint("Utiliser le barème de points 2026")
                if year != nil {
                    chartToggle("Cumul", icon: "sum", selected: cumulative, compact: compact) { cumulative.toggle() }
                }
            }
        }
    }

    private func chartToggle(_ title: String, icon: String, selected: Bool, compact: Bool,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                if !compact { Text(title) }
            }
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(height: 32)
                .foregroundStyle(selected ? Color.cyan : Color.primary)
                .modifier(HomeGlass(radius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func inspect(at x: CGFloat, id: String, axis: ChartAxis, fullWidth: Bool) {
        guard !axis.keys.isEmpty, let chartWidth = chartWidths[id], chartWidth > 0 else { return }
        let insets = HomeDriverDashboardGraph.plotInsets(for: chartWidth, fullWidth: fullWidth,
                                                         byGrandPrix: axis.year != nil)
        let width = max(1, chartWidth - insets.left - insets.right)
        let fraction = min(1, max(0, (x - insets.left) / width))
        let index = Int((fraction * CGFloat(axis.keys.count - 1)).rounded())
        inspectionExpiry = nil
        if inspectedChart != id || inspectedKey != axis.keys[index] {
            inspectedChart = id
            inspectedKey = axis.keys[index]
            HomeHaptics.tick()
        }
    }

    private func clearInspection() {
        inspectionExpiry = nil
        inspectedChart = nil
        inspectedKey = nil
    }

    private func chartInspection(key: Int, value: Double?, raceYear: Int?, metric: HomeTeamMetric) -> some View {
        let event = raceYear == nil ? nil : drivers?.events.first { $0.id == key }
        let race = raceYear.flatMap { team.season($0) }?.races.first { $0.id == key }
        let entries: [String] = race?.driverIDs ?? []
        let names = entries.compactMap { id in
            drivers?.drivers.first { $0.id == id }
        }
        let rank = raceYear == nil ? team.season(key)?.rank : race?.rank
        return VStack(alignment: .leading, spacing: 4) {
            Text(event?.name ?? String(raceYear ?? key)).font(.caption.weight(.semibold))
            if let event {
                let circuit = event.circuitId?.replacingOccurrences(of: "-", with: " ").capitalized
                Text(["Manche \(event.round)", circuit].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let value {
                Text(metric.formatted(value) + ([.points, .modernPoints, .championship, .pointsPerRace].contains(metric) ? " pts" : ""))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if raceYear == nil, metric != .rank, let rank {
                Text("Classement P\(rank)").font(.caption2).foregroundStyle(.secondary)
            }
            ForEach(names) { driver in
                HStack(spacing: 10) {
                    Text(driver.name).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(race?.driverPositions?[driver.id] ?? inspectedResults[driver.id]?[key] ?? "—").monospacedDigit()
                }
                .font(.caption2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minWidth: 130, maxWidth: 215, alignment: .leading)
        .modifier(HomeGlass(radius: 16))
        .allowsHitTesting(false)
    }

    private func loadInspectionResults(for ids: [String]) async {
        guard let drivers else { return }
        var constructorByRace: [Int: String] = [:]
        for season in team.seasons {
            let constructor = team.identity(in: season.year).id
            for race in season.races { constructorByRace[race.id] = constructor }
        }
        for id in ids where inspectedResults[id] == nil {
            guard !Task.isCancelled, let driver = drivers.drivers.first(where: { $0.id == id }),
                  let participations = try? await HomeDriverArchive.participations(for: driver) else { continue }
            var positions: [Int: String] = [:]
            for entry in participations {
                guard let constructor = constructorByRace[entry.raceId] else { continue }
                let results = entry.sessions[.race]?.filter { $0.constructorId == constructor } ?? []
                if let place = results.compactMap(\.positionNumber).filter({ $0 > 0 }).min() {
                    positions[entry.raceId] = "P\(place)"
                } else if let status = results.first?.positionText {
                    positions[entry.raceId] = status
                }
            }
            if !Task.isCancelled { inspectedResults[id] = positions }
        }
    }

    private func value(_ metric: HomeTeamMetric, for candidate: Team, years: Set<Int>?) -> Double? {
        if metric == .rank {
            let season = year ?? archive.latestYear
            return candidate.season(season)?.rank.map { Double($0) }
        }
        if let year, metric == .titles || metric == .seasons {
            guard years?.isEmpty != true else { return nil }
            return metric.value(candidate.record(years: Set(candidate.years.filter { $0 <= year })))
        }
        return metric.value(candidate.record(years: years))
    }

    private func metricCard(_ metric: HomeTeamMetric, years: Set<Int>?, minimumHeight: CGFloat,
                            span: Int, heightUnits: Int) -> some View {
        let growth = min(1.4, 1 + CGFloat(max(0, heightUnits - 2)) * 0.08 + CGFloat(max(0, span - 2)) * 0.025)
        let principal = value(metric, for: team, years: years)
        return Button { if draft == nil { panel = .rank(metric) } } label: {
            let title = metric == .rank && year == nil ? "Classement \(archive.latestYear)" : metric.rawValue
            informationCard(title, symbol: metric.symbol, minimumHeight: minimumHeight, titleSize: 12 * growth) {
                HStack(alignment: .bottom, spacing: 5) {
                    HomeRollingNumber(value: principal, step: metric.span == 3 ? 0.01 : 1) { metric.formatted($0) }
                        .font(.system(size: 20 * growth, weight: .semibold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.58)
                    Spacer(minLength: 0)
                    if !opponents.isEmpty {
                        VStack(alignment: .trailing, spacing: 1) {
                            ForEach(opponents) { candidate in
                                HStack(spacing: 3) {
                                    comparisonDot(candidate)
                                        .accessibilityLabel(candidate.identity(in: year).name)
                                    HomeRollingNumber(value: value(metric, for: candidate, years: years),
                                                      step: metric.span == 3 ? 0.01 : 1, alignment: .trailing) {
                                        metric.formatted($0)
                                    }
                                }
                                .accessibilityElement(children: .combine)
                                .lineLimit(1)
                                .font(.system(size: 11 * growth).monospacedDigit())
                            }
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func comparisonDot(_ candidate: Team) -> some View {
        Circle()
            .fill(colour(of: candidate, in: year))
            .frame(width: 7, height: 7)
    }

    private func informationCard<Content: View>(_ title: String, symbol: String, minimumHeight: CGFloat = 0,
                                                titleSize: CGFloat = 12, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: symbol)
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .topLeading)
        .modifier(HomeGlass(radius: 19))
        .background {
            let colour = glow(in: year)
            SwiftUI.TimelineView(.animation(paused: tintTransition == nil)) { timeline in
                let tint = tintTransition.map {
                    HomeCareerColour.transition(from: $0.glow, to: colour, began: $0.began, at: timeline.date)
                } ?? colour
                RoundedRectangle(cornerRadius: 19)
                    .fill(.radialGradient(colors: [tint.opacity(0.30), .clear],
                                          center: .leading, startRadius: 0, endRadius: 240))
            }
        }
        .modifier(HomeDriverProfileScrollBlur(height: fade.height))
        .contentShape(Rectangle())
    }

    private struct CircuitSummary {
        let name: String
        var wins = 0
        var podiums = 0
        var points = 0.0
    }

    private func bestCircuit(_ record: Record) -> CircuitSummary? {
        let calendar: [HomeDriverArchive.GrandPrix] = drivers?.events ?? []
        let events = Dictionary(uniqueKeysWithValues: calendar.map { ($0.id, $0) })
        var circuits: [String: CircuitSummary] = [:]
        for race in record.races {
            guard let event = events[race.id], let id = event.circuitId else { continue }
            var row = circuits[id, default: CircuitSummary(name: id.replacingOccurrences(of: "-", with: " ").capitalized)]
            row.wins += race.wins
            row.podiums += race.podiums
            row.points += race.points
            circuits[id] = row
        }
        return circuits.values.filter { $0.wins > 0 || $0.podiums > 0 || $0.points > 0 }.sorted {
            if ($0.wins, $0.podiums, $0.points) != ($1.wins, $1.podiums, $1.points) {
                return ($0.wins, $0.podiums, $0.points) > ($1.wins, $1.podiums, $1.points)
            }
            return $0.name < $1.name
        }.first
    }

    private func openDriver(_ id: String) {
        guard let driver = drivers?.drivers.first(where: { $0.id == id }) else { return }
        HomeHaptics.navigation()
        withAnimation(animation) {
            if let index = driverPath.firstIndex(where: { $0.id == id }) {
                driverPath = Array(driverPath.prefix(index + 1))
            } else {
                driverPath.append(driver)
            }
        }
    }

    private func closeDriver() {
        withAnimation(animation) { _ = driverPath.popLast() }
    }

    private func toggleOpponent(_ candidate: Team) {
        var all = comparisonSelections
        var ids = opponents.map(\.id)
        if ids.contains(candidate.id) {
            ids.removeAll { $0 == candidate.id }
        } else {
            guard ids.count < 2 else { return }
            ids.append(candidate.id)
        }
        all[profileID] = ids
        if let data = try? JSONEncoder().encode(all) {
            savedOpponents = data
            debugComparisonOverridden = homeDashboardDebugEnabled
        }
    }

    @ViewBuilder
    private func panelContents(_ panel: Panel, drag: HomePanelDrag, scroll: HomePanelDrag,
                               atTop: Binding<Bool>) -> some View {
        if panel == .catalogue {
            HomeDashboardCatalogueScroll(scroll: scroll, atTop: atTop) {
                Text("Ajouter une bulle").font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(drag)
            } content: { fadeHeight in
                teamCatalogueOptions(fadeHeight: fadeHeight)
            }
            .padding(.horizontal, 20)
        } else {
            let heading = switch panel {
            case .opponents: compareTitle
            case .catalogue: "Ajouter une bulle"
            case .roster: rosterTitle
            case .rank(let metric): metric.rawValue
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(heading).font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                    .contentShape(Rectangle())
                    .gesture(drag)
                if panel == .opponents {
                    TextField(isEngine ? "Rechercher un motoriste" : "Rechercher une écurie", text: $opponentQuery)
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .modifier(HomeGlass(radius: 20, clear: true))
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 9) {
                        switch panel {
                        case .opponents:
                            opponentRows
                        case .catalogue:
                            EmptyView()
                        case .roster:
                            rosterDetails
                        case .rank(let metric):
                            rankingRows(metric)
                        }
                    }
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y <= -geometry.contentInsets.top + 1
                } action: { _, top in
                    atTop.wrappedValue = top
                }
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(scroll)
            }
            .padding(.horizontal, 20)
        }
    }

    private var opponentRows: some View {
        let latestYear = archive.latestYear
        let names: [Team] = archive.teams.filter { candidate in
            candidate.id != team.id && (opponentQuery.isEmpty || candidate.matches(opponentQuery))
        }
        let matches: [Team] = names.sorted { left, right in
            let lhs = left.lastYear == latestYear
            let rhs = right.lastYear == latestYear
            return lhs == rhs ? left.name < right.name : lhs
        }
        let selectedIDs = Set(opponents.map(\.id))
        return ForEach(matches) { candidate in
            let selected = selectedIDs.contains(candidate.id)
            checkRow(candidate.name, selected: selected) { toggleOpponent(candidate) }
                .disabled(!selected && selectedIDs.count == 2)
        }
    }

    private func teamCatalogueOptions(fadeHeight: CGFloat) -> some View {
        let summary = team.record(years: year.map { Set([$0]) })
        let years = comparisonYears
        let existing = Set((draft ?? []).map(\.id))
        return VStack(spacing: 10) {
            Button {
                withAnimation(dashboardAnimation) { draft = defaultTeamLayout }
                panel = nil
            } label: {
                Label("Rétablir les bulles d’origine", systemImage: "arrow.counterclockwise")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .modifier(HomeGlass(radius: 20, clear: true))
            }
            .buttonStyle(.plain)
            .modifier(HomeDashboardCatalogueFade(height: fadeHeight))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 10)], spacing: 10) {
                ForEach(teamCatalogue.filter { !existing.contains($0.id) }, id: \.id) { tile in
                    Button {
                        withAnimation(dashboardAnimation) { draft?.append(tile) }
                        panel = nil
                    } label: {
                        teamTileContent(tile, summary: summary, years: years, interactive: false)
                            .allowsHitTesting(false)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(teamWidgetTitle(tile))
                    .modifier(HomeDashboardCatalogueFade(height: fadeHeight))
                }
            }
        }
    }

    private func motoristExplanation(_ metric: HomeTeamMetric) -> String {
        switch metric {
        case .grandsPrix: "Grands Prix disputés par au moins une voiture équipée de ce moteur."
        case .points: "Points de course et de sprint des voitures équipées de ce moteur, toutes écuries confondues."
        case .modernPoints: "Points des voitures équipées de ce moteur, recalculés au barème 2026."
        case .wins: "Grands Prix remportés par une voiture équipée de ce moteur."
        case .podiums: "Voitures équipées de ce moteur classées dans les trois premières positions."
        case .retirements: "Abandons des voitures équipées de ce moteur, toutes causes confondues."
        default: metric.explanation
        }
    }

    @ViewBuilder
    private func rankingRows(_ metric: HomeTeamMetric) -> some View {
        let rows = rankedTeams(for: metric)
        Text(isEngine ? motoristExplanation(metric) : metric.explanation)
            .font(.subheadline).foregroundStyle(.secondary)
        if let score = rows.first(where: { $0.id == team.id })?.value {
            let ahead = rows.filter { metric.preferredValueIsLower ? $0.value < score : $0.value > score }.count
            Label("\(team.name) · \(ahead + 1) / \(rows.count)", systemImage: "medal")
                .font(.subheadline.weight(.semibold))
        }
        ForEach(rows) { row in
            LabeledContent {
                Text(metric.formatted(row.value))
            } label: {
                Button {
                    panel = nil
                    let destinationYear = metric == .rank ? (year ?? archive.latestYear) : year
                    openTeam(row.id, destinationYear)
                } label: {
                    Text(row.name)
                }
                .buttonStyle(.plain)
            }
            .fontWeight(row.id == team.id ? .bold : .regular)
            .frame(minHeight: 34)
        }
    }

    private func rankedTeams(for metric: HomeTeamMetric) -> [RankedTeam] {
        var rows: [RankedTeam] = []
        let period: Set<Int>? = metric == .rank ? [year ?? archive.latestYear] : nil
        for candidate in archive.teams {
            guard let score = metric.value(candidate.record(years: period)) else { continue }
            let name = metric == .rank ? candidate.identity(in: year ?? archive.latestYear).name : candidate.name
            rows.append(RankedTeam(id: candidate.id, name: name, value: score))
        }
        let positive = rows.filter { $0.value > 0 }
        if !positive.isEmpty { rows = positive }
        return rows.sorted { lhs, rhs in
            if lhs.value == rhs.value { return lhs.name < rhs.name }
            return metric.preferredValueIsLower ? lhs.value < rhs.value : lhs.value > rhs.value
        }
    }

    private func checkRow(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.blue : Color.secondary)
            }
            .frame(minHeight: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct HomeDriverArtwork: View {
    let driver: HomeDriverArchive.Driver
    let portrait: HomeDriverMedia.Portrait?
    let flag: String?

    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .bottom) {
                if let flag, let data = Data(base64Encoded: flag), let flagImage = UIImage(data: data) {
                    Image(uiImage: flagImage).resizable().scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .opacity(0.52)
                } else {
                    Rectangle().fill(.white.opacity(0.07))
                }
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: size.width, height: size.height, alignment: .bottom)
                        .offset(y: 2)
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: size.height * 0.42, weight: .light))
                        .foregroundStyle(.white.opacity(0.68))
                        .frame(width: size.width, height: size.height)
                }
            }
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0),
                                       .init(color: .white, location: 0.22),
                                       .init(color: .white, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
        }
        .task(id: portrait?.url) {
            image = nil
            guard let portrait else { return }
            let png = await HomeDriverPortraitCache.shared.imageData(for: portrait, driverID: driver.id)
            if !Task.isCancelled, let png { image = UIImage(data: png) }
        }
    }
}

private actor HomeDriverPortraitCache {
    static let shared = HomeDriverPortraitCache()
    private var inFlight: [URL: Task<Data?, Never>] = [:]

    func imageData(for portrait: HomeDriverMedia.Portrait, driverID: String) async -> Data? {
        if let pending = inFlight[portrait.url] { return await pending.value }
        let request = Task.detached(priority: .utility) { await Self.load(portrait, driverID: driverID) }
        inFlight[portrait.url] = request
        let result = await request.value
        inFlight[portrait.url] = nil
        return result
    }

    private static func load(_ portrait: HomeDriverMedia.Portrait, driverID: String) async -> Data? {
        if let local = Bundle.main.url(forResource: driverID, withExtension: "png", subdirectory: "DriverPortraits"),
           let data = try? Data(contentsOf: local) {
            return data
        }
        if let local = Bundle.main.url(forResource: driverID, withExtension: "png"),
           let data = try? Data(contentsOf: local) {
            return data
        }
        let manager = FileManager.default
        let directory = manager.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("FormuliveDriverPortraits", isDirectory: true)
        let key = SHA256.hash(data: Data(("crop2|" + portrait.url.absoluteString).utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
        let cache = directory?.appendingPathComponent("\(driverID)-\(key).png")
        if let cache, let data = try? Data(contentsOf: cache) { return data }
        guard let (data, response) = try? await URLSession.shared.data(from: portrait.url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 420
              ] as CFDictionary),
              let cutout = portrait.transparent && hasAlpha(image) ? portraitCrop(image) : isolateSubject(image) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cutout, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let png = output as Data
        if let directory, let cache {
            try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
            try? png.write(to: cache, options: .atomic)
        }
        return png
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly: true
        default: false
        }
    }

    private static func portraitCrop(_ image: CGImage) -> CGImage {
        let side = min(image.width, image.height)
        guard image.height > side * 3 / 2 else { return image }
        let crop = CGRect(x: 0, y: 0, width: image.width, height: side * 5 / 4)
        return image.cropping(to: crop) ?? image
    }

    private static func isolateSubject(_ image: CGImage) -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        guard (try? handler.perform([request])) != nil,
              let observation = request.results?.first, observation.allInstances.count == 1,
              let masked = try? observation.generateMaskedImage(
                  ofInstances: observation.allInstances, from: handler, croppedToInstancesExtent: true
              ) else { return nil }
        let result = CIImage(cvPixelBuffer: masked)
        return CIContext().createCGImage(result, from: result.extent)
    }
}

private struct HomeDriverDirectory: View {
    typealias Driver = HomeDriverArchive.Driver

    private enum SearchKind: String, CaseIterable {
        case name = "Nom ou prénom"
        case number = "Numéro permanent"
        case country = "Pays"
        case team = "Écurie"
        case year = "Saison"
    }

    let serverURL: URL
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    private var searchLayout = HomeDirectorySearchLayout()
    @FocusState private var searching: Bool
    @State private var archive: HomeDriverArchive?
    @State private var media = HomeDriverMedia()
    @State private var loadFailed = false
    @State private var query = ""
    @State private var historical = false
    @State private var selectedYear: Int?
    @State private var scrollPosition: CGFloat = 0
    @State private var rowsVisible = false
    @State private var sessions: [HomeSessionArchive.Session] = []
    @State private var liveResults: [Int: HomeSessionArchive.Results] = [:]
    @State private var currentRoster: Set<String>?
    @State private var liveRanks: [String: Int] = [:]
    @State private var directoryTopY: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var profilePath: [ProfileSelection] = []

    private struct ProfileSelection: Identifiable {
        let id = UUID()
        let driver: Driver
        let initialYear: Int?
    }

    private var topFade: HomeListTopFade {
        HomeListTopFade(displayScale: displayScale, available: directoryTopY)
    }

    var body: some View {
        ZStack {
            VStack(spacing: 8) {
                header
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY + 8 } action: { directoryTopY = $0 }
                    .zIndex(1)
                if let archive {
                    directory(archive)
                        .padding(.top, -topFade.overlap)
                        .overlay(alignment: .bottomLeading) {
                            footer
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
                        }
                } else if loadFailed {
                    ContentUnavailableView("Archives pilotes indisponibles", systemImage: "tray",
                                           description: Text("Ajoutez F1Drivers.json aux ressources de Formulive."))
                } else {
                    ProgressView("Chargement des pilotes…")
                        .frame(maxHeight: .infinity)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(.black)
            .allowsHitTesting(profilePath.isEmpty)
            .accessibilityHidden(!profilePath.isEmpty)

            if let archive {
                ForEach(profilePath) { profile in
                    let isTop = profile.id == profilePath.last?.id
                    HomeDriverProfile(driver: profile.driver, archive: archive,
                                      serverURL: serverURL, media: media,
                                      initialYear: profile.initialYear,
                                      close: { _ = profilePath.popLast() },
                                      openDriver: { openProfile($0, archive: archive) })
                        .opacity(isTop ? 1 : 0)
                        .allowsHitTesting(isTop)
                        .accessibilityHidden(!isTop)
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: profilePath.map(\.id))
        .background(.black)
        .task {
            guard archive == nil else { return }
            do {
                let loaded = try await HomeDriverArchive.load()
                try Task.checkCancellation()
                archive = loaded
                media = await HomeDriverMedia.load()
            } catch {
                if !Task.isCancelled { loadFailed = true }
            }
        }
        .task(id: archive?.source.throughDate) {
            if let archive { await refreshDirectory(archive) }
        }
    }

    private var header: some View {
        HStack {
            Button {
                if historical {
                    HomeHaptics.navigation()
                    historical = false
                    query = ""
                    searching = false
                } else {
                    close()
                }
            } label: {
                Image(systemName: "chevron.left")
                    .frame(width: 44, height: 44)
                    .modifier(HomeGlass(radius: 22))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Retour")
            Text(historical ? "Anciens pilotes" : "Pilotes").font(.headline)
            Spacer()
            if let archive, !historical {
                yearMenu(archive)
            }
        }
        .zIndex(1)
    }

    private func yearMenu(_ archive: HomeDriverArchive) -> some View {
        let years = Set(archive.events.map(\.year)).sorted(by: >)
        let groups = Dictionary(grouping: years) { $0 / 10 * 10 }
        return Menu {
            Button {
                selectYear(nil)
            } label: {
                if selectedYear == nil { Label("Grille actuelle", systemImage: "checkmark") }
                else { Text("Grille actuelle") }
            }
            ForEach(groups.keys.sorted(by: >), id: \.self) { decade in
                Menu("Années \(String(decade))") {
                    ForEach(groups[decade] ?? [], id: \.self) { year in
                        Button {
                            selectYear(year)
                        } label: {
                            if selectedYear == year { Label(String(year), systemImage: "checkmark") }
                            else { Text(String(year)) }
                        }
                    }
                }
            }
        } label: {
            Label(String(selectedYear ?? seasonYear(archive)), systemImage: "chevron.down")
                .font(.subheadline.monospacedDigit())
                .padding(.horizontal, 14)
                .frame(height: 44)
                .modifier(HomeGlass(radius: 22))
        }
        .tint(.white)
        .accessibilityLabel("Filtrer par saison")
        .accessibilityValue(selectedYear.map { String($0) } ?? "Grille actuelle")
    }

    private func selectYear(_ year: Int?) {
        guard selectedYear != year else { return }
        HomeHaptics.selection()
        selectedYear = year
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !searching && !historical && query.isEmpty {
                Button {
                    HomeHaptics.navigation()
                    historical = true
                } label: {
                    footerLabel("Anciens pilotes", icon: "clock.arrow.circlepath")
                }
                .buttonStyle(.plain)
                .padding(.trailing, searchLayout.trailing)
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Nom, numéro, pays, écurie ou année", text: $query)
                    .focused($searching)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit { searching = false }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Effacer la recherche")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(.black.opacity(0.72), in: Capsule())
            .modifier(HomeGlass(radius: 22))
            .padding(.trailing, searchLayout.trailing)
        }
        .padding(.bottom, searchLayout.bottomPadding)
    }

    private func footerLabel(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .modifier(HomeGlass(radius: 19))
    }

    private func constructors(_ driver: Driver, year: Int?) -> [String] {
        let seasons = driver.seasons.filter { year == nil || $0.year == year }
        var seen = Set<String>()
        return seasons.flatMap(\.constructors).filter { seen.insert($0).inserted }
    }

    private func directory(_ archive: HomeDriverArchive) -> some View {
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let active = activeIDs(archive)
        let year = selectedYear ?? seasonYear(archive)
        let drivers = championshipOrder(archive, active: active, year: year)
        let fade = topFade
        return GeometryReader { geometry in
            ScrollView {
                if !input.isEmpty {
                    searchResults(input, archive: archive)
                } else if historical {
                    historicalList(archive, active: active)
                } else {
                    if drivers.isEmpty {
                        ContentUnavailableView("Aucun pilote pour ces filtres", systemImage: "person.2")
                    } else {
                        championshipList(drivers, archive: archive, year: year,
                                         height: max(0, geometry.size.height - fade.overlap - footerHeight))
                    }
                }
            }
            .id(ListScope(historical: historical, year: selectedYear))
            .contentMargins(.top, fade.overlap, for: .scrollContent)
            .contentMargins(.bottom, footerHeight + geometry.safeAreaInsets.bottom, for: .scrollContent)
            .coordinateSpace(name: HomeListTopFade.space)
            .mask(alignment: .top) { fade.visibilityMask }
            .ignoresSafeArea(.container, edges: .bottom)
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .scrollTargetBehavior(HomeDriverListSnap(count: input.isEmpty && !historical ? drivers.count : 0))
            .onChange(of: input) { scrollPosition = 0 }
            .onScrollGeometryChange(for: CGFloat.self) {
                ($0.contentOffset.y + $0.contentInsets.top) / HomeCircuitListSnap.pitch
            } action: { previous, position in
                if input.isEmpty && !historical {
                    scrollPosition = position
                    if rowsVisible, previous.rounded() != position.rounded() { HomeHaptics.tick() }
                }
            }
            .task {
                scrollPosition = 0
                rowsVisible = false
                try? await Task.sleep(for: .milliseconds(35))
                if !Task.isCancelled { rowsVisible = true }
            }
            .refreshable {
                liveResults.removeAll()
                await refreshDirectory(archive)
            }
        }
    }

    private struct ListScope: Hashable {
        let historical: Bool
        let year: Int?
    }

    private func championshipList(_ drivers: [Driver], archive: HomeDriverArchive, year: Int, height: CGFloat) -> some View {
        let position = min(max(0, scrollPosition), CGFloat(max(0, drivers.count - 1)))
        return LazyVStack(spacing: HomeDriverListSnap.cardSpacing) {
            ForEach(Array(drivers.enumerated()), id: \.element.id) { index, driver in
                let emphasis = HomeDriverListSnap.emphasis(for: index, at: position)
                let rank = rank(driver, year: year).map { "P\($0)" }
                    ?? driver.seasons.first { $0.year == year }?.positionText ?? "—"
                let teams = constructors(driver, year: year)
                cardLink(driver, archive: archive, subtitle: driver.nationality, teams: teams,
                         badge: rank, emphasis: emphasis, initialYear: selectedYear)
                    .opacity(rowsVisible || reduceMotion ? Double(0.80 + 0.20 * emphasis) : 0)
                    .offset(y: rowsVisible || reduceMotion ? 0 : 42)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.33)
                        .delay(Double(min(index, 7)) * 0.04), value: rowsVisible)
            }
        }
        .padding(.bottom, max(12, height - HomeDriverListSnap.cardHeight(emphasis: 1)))
    }

    private func historicalList(_ archive: HomeDriverArchive, active: Set<String>) -> some View {
        let filtered = archive.drivers.filter { !active.contains($0.id) }
        let groups = Dictionary(grouping: filtered, by: lastStart)
        return LazyVStack(alignment: .leading, spacing: 6, pinnedViews: [.sectionHeaders]) {
            ForEach(groups.keys.sorted(by: >), id: \.self) { year in
                Section {
                    ForEach(groups[year] ?? []) { driver in
                        cardLink(driver, archive: archive, subtitle: subtitle(driver),
                                 teams: constructors(driver, year: year))
                    }
                } header: {
                    sectionHeading("Dernier départ · \(year)")
                }
            }
        }
        .padding(.bottom, 8)
    }

    private func searchResults(_ query: String, archive: HomeDriverArchive) -> some View {
        let year = historical ? nil : selectedYear
        let active = historical ? activeIDs(archive) : []
        let filtered = archive.drivers.filter { driver in
            !active.contains(driver.id) &&
                (year.map { year in driver.seasons.contains { $0.year == year && $0.totalRaceStarts > 0 } } ?? true)
        }
        let teamIDs = matchingTeams(query, archive: archive)
        let years = Set(queryTokens(query).compactMap { token -> Int? in
            let digits = token.drop(while: { $0 == "#" })
            return digits.count > 2 && digits.allSatisfy(\.isNumber) ? Int(digits) : nil
        })
        let groups = matches(query, drivers: filtered, teamIDs: teamIDs, year: year, years: years)
        return LazyVStack(alignment: .leading, spacing: 6, pinnedViews: [.sectionHeaders]) {
            if groups.isEmpty {
                ContentUnavailableView.search(text: query)
            }
            ForEach(groups, id: \.kind) { group in
                Section {
                    ForEach(group.drivers) { driver in
                        cardLink(driver, archive: archive, subtitle: subtitle(driver),
                                 teams: group.kind == .team
                                    ? matchingConstructors(driver, teamIDs: teamIDs, year: year, years: years)
                                    : constructors(driver, year: year ?? lastStart(driver)),
                                 initialYear: year)
                    }
                } header: {
                    sectionHeading(group.kind.rawValue)
                }
            }
        }
        .padding(.bottom, 8)
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .background(.black)
            .modifier(topFade)
            .accessibilityAddTraits(.isHeader)
    }

    private func queryTokens(_ query: String) -> [Substring] {
        query.split(whereSeparator: { $0.isWhitespace || ",;/".contains($0) })
    }

    private func matchingTeams(_ query: String, archive: HomeDriverArchive) -> Set<String> {
        let terms = queryTokens(query)
            .filter { $0.contains(where: \.isLetter) }
            .map { HomeDriverArchive.nameKey(String($0)) }
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return [] }
        let aliases = ["red-bull": "Red Bull Racing", "haas": "Haas F1 Team",
                       "mclaren": "McLaren Racing", "mercedes": "Mercedes AMG Petronas",
                       "ferrari": "Scuderia Ferrari", "rb": "Racing Bulls", "racing-bulls": "Racing Bulls RB",
                       "aston-martin": "Aston Martin Aramco", "kick-sauber": "Stake F1 Team Kick Sauber"]
        return Set(archive.constructors.compactMap { id, name in
            let key = HomeDriverArchive.nameKey([name, id, aliases[id] ?? ""].joined(separator: " "))
            return terms.allSatisfy { key.contains($0) } ? id : nil
        })
    }

    private func matchingConstructors(_ driver: Driver, teamIDs: Set<String>, year: Int?, years: Set<Int>) -> [String] {
        guard !teamIDs.isEmpty else { return [] }
        var seen = Set<String>()
        return driver.seasons.filter { season in
            (year == nil || season.year == year) && (years.isEmpty || years.contains(season.year))
        }.flatMap(\.constructors).filter { teamIDs.contains($0) && seen.insert($0).inserted }
    }

    private func matches(_ query: String, drivers: [Driver], teamIDs: Set<String>,
                         year: Int?, years: Set<Int>) -> [(kind: SearchKind, drivers: [Driver])] {
        let tokens = queryTokens(query)
        let words = tokens.filter { token in
            token.contains(where: \.isLetter) &&
                token.allSatisfy { $0.isLetter || "'’-.".contains($0) }
        }.map(String.init)
        let text = words.joined(separator: " ")
        let numbers = tokens.compactMap { token -> (value: Int, digits: Int)? in
            let digits = token.drop(while: { $0 == "#" })
            guard let value = Int(digits), digits.allSatisfy(\.isNumber) else { return nil }
            return (value, digits.count)
        }
        let driverNumbers = Set(numbers.filter { $0.digits <= 2 }.map(\.value))
        return SearchKind.allCases.compactMap { kind in
            let found = drivers.filter { driver in
                switch kind {
                case .name:
                    return !words.isEmpty && words.allSatisfy { word in
                        driver.name.localizedStandardContains(word) || driver.fullName.localizedStandardContains(word)
                    }
                case .number:
                    return driver.permanentNumber.flatMap(Int.init).map { driverNumbers.contains($0) } ?? false
                case .country:
                    guard !text.isEmpty else { return false }
                    let codes = [driver.countryCode, driver.birthCountryCode].compactMap { $0 }
                    return driver.nationality.localizedStandardContains(text) ||
                        (driver.birthCountryName?.localizedStandardContains(text) ?? false) ||
                        codes.contains { code in
                            code.caseInsensitiveCompare(text) == .orderedSame ||
                            (Locale.current.localizedString(forRegionCode: code)?.localizedStandardContains(text) ?? false)
                        }
                case .team:
                    return !matchingConstructors(driver, teamIDs: teamIDs, year: year, years: years).isEmpty
                case .year:
                    return driver.seasons.contains { $0.totalRaceStarts > 0 && years.contains($0.year) }
                }
            }
            return found.isEmpty ? nil : (kind, found)
        }
    }

    private func cardLink(_ driver: Driver, archive: HomeDriverArchive, subtitle: String, teams: [String],
                          badge: String? = nil, emphasis: CGFloat = 0, initialYear: Int? = nil) -> some View {
        Button {
            HomeHaptics.navigation()
            searching = false
            profilePath.append(ProfileSelection(driver: driver, initialYear: initialYear))
        } label: {
            HomeDriverCard(driver: driver, archive: archive, media: media, subtitle: subtitle,
                           teams: teams, badge: badge, emphasis: emphasis)
        }
        .buttonStyle(.plain)
        .modifier(topFade)
    }

    private func openProfile(_ id: String, archive: HomeDriverArchive) {
        guard profilePath.last?.driver.id != id,
              let driver = archive.drivers.first(where: { $0.id == id }) else { return }
        if let index = profilePath.firstIndex(where: { $0.driver.id == id }) {
            profilePath.removeSubrange((index + 1)...)
        } else {
            profilePath.append(ProfileSelection(driver: driver, initialYear: nil))
        }
    }

    private func subtitle(_ driver: Driver) -> String {
        let last = lastStart(driver)
        let first = driver.seasons.last { $0.totalRaceStarts > 0 }?.year ?? last
        return first == last ? "\(driver.nationality) · \(last)" : "\(driver.nationality) · \(first)–\(last)"
    }

    private func lastStart(_ driver: Driver) -> Int {
        driver.seasons.first { $0.totalRaceStarts > 0 }?.year ?? driver.seasons.first?.year ?? 0
    }

    private func seasonYear(_ archive: HomeDriverArchive) -> Int {
        max(archive.events.last?.year ?? 1950, sessions.first?.year ?? 1950)
    }

    private func activeIDs(_ archive: HomeDriverArchive) -> Set<String> {
        currentRoster ?? Set(archive.latestRaceDriverIDs ?? archive.drivers.filter {
            $0.seasons.first?.year == seasonYear(archive)
        }.map(\.id))
    }

    private func rank(_ driver: Driver, year: Int) -> Int? {
        if selectedYear == nil, let rank = liveRanks[driver.id] { return rank }
        return driver.seasons.first { $0.year == year }?.positionText.flatMap { Int($0) }
    }

    private func championshipOrder(_ archive: HomeDriverArchive, active: Set<String>, year: Int) -> [Driver] {
        archive.drivers.filter { driver in
            if selectedYear == nil { return active.contains(driver.id) }
            return driver.seasons.contains { $0.year == year && $0.totalRaceStarts > 0 }
        }.sorted {
            let left = rank($0, year: year) ?? Int.max
            let right = rank($1, year: year) ?? Int.max
            if left != right { return left < right }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func refreshDirectory(_ archive: HomeDriverArchive) async {
        await refreshSessions()
        let year = Calendar.current.component(.year, from: .now)
        guard let latestRace = try? await HomeSessionArchive.latestDriverRace(year: year, serverURL: serverURL),
              String(latestRace.session.dateStart.prefix(10)) > archive.source.throughDate,
              !Task.isCancelled else { return }
        async let roster = try? HomeSessionArchive.driverRoster(for: latestRace.session, serverURL: serverURL)
        async let standings = try? HomeFIADecisions.latestDriverStandings(season: year, serverURL: serverURL,
                                                                         title: latestRace.meeting.meetingName)
        let (drivers, positions) = await (roster, standings)
        guard !Task.isCancelled else { return }
        if let drivers {
            let names = Set(drivers.compactMap(\.fullName).map(HomeDriverArchive.nameKey))
            let codes = Set(drivers.compactMap(\.nameAcronym).map { $0.uppercased() })
            let matched = archive.drivers.filter { driver in
                names.contains(HomeDriverArchive.nameKey(driver.name)) ||
                names.contains(HomeDriverArchive.nameKey(driver.fullName)) ||
                (lastStart(driver) >= year - 1 && (driver.abbreviation.map { codes.contains($0.uppercased()) } ?? false))
            }
            if matched.count >= 16 { currentRoster = Set(matched.map(\.id)) }
        }
        if let positions, !positions.isEmpty {
            let candidates = activeIDs(archive)
            let ranks: [(String, Int)] = archive.drivers.compactMap { driver in
                guard candidates.contains(driver.id) else { return nil }
                return HomeFIADecisions.championshipPosition(for: driver.name, in: positions).map { (driver.id, $0) }
            }
            if ranks.count >= candidates.count / 2 {
                liveRanks = Dictionary(uniqueKeysWithValues: ranks)
            }
        }
    }

    private func refreshSessions() async {
        let year = Calendar.current.component(.year, from: .now)
        do {
            let recent = try await HomeSessionArchive.recentDriverSessions(year: year, serverURL: serverURL)
            try Task.checkCancellation()
            sessions = recent
        } catch { return }
    }
}

private struct HomeDirectorySearchLayout: DynamicProperty {
    @Environment(\.appBottomMenuTrailingSpace) var trailing
    @Environment(\.appBottomControlsOffset) private var controlsOffset

    var bottomPadding: CGFloat {
        guard trailing > 8 else { return 6 }
        let menuRadius = (trailing - 8) / 2
        return 16 + menuRadius - controlsOffset - 22
    }
}

private struct HomeListTopFade: ViewModifier {
    static let space = "home-list-scroll"
    let overlap: CGFloat
    private let fadeLength: CGFloat
    private let fullBlurY: CGFloat

    init(displayScale: CGFloat, available: CGFloat) {
        let blurLength: CGFloat = 150
        let fadeOffset: CGFloat = 100
        let totalHeight = fadeOffset + blurLength
        let pointsPerPixel = min(1 / max(displayScale, 1), max(0, available) / totalHeight)
        overlap = totalHeight * pointsPerPixel
        fadeLength = blurLength * pointsPerPixel
        fullBlurY = overlap - blurLength * pointsPerPixel
    }

    var visibilityMask: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                .frame(height: fadeLength)
            Rectangle().fill(.white)
        }
    }

    func body(content: Content) -> some View {
        content.modifier(HomeDriverProfileScrollBlur(height: overlap - fullBlurY, space: Self.space,
                                                      bandTop: fullBlurY))
    }
}

private struct HomeDashboardCatalogueFade: ViewModifier {
    static let space = "home-dashboard-catalogue"
    let height: CGFloat

    func body(content: Content) -> some View {
        content.modifier(HomeDriverProfileScrollBlur(height: height, space: Self.space))
    }
}

private struct HomeDashboardCatalogueScroll<Header: View, Content: View>: View {
    let scroll: HomePanelDrag
    @Binding var atTop: Bool
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: (CGFloat) -> Content

    @State private var headerHeight: CGFloat = 44

    var body: some View {
        let fadeHeight = headerHeight + 12
        ScrollView {
            content(fadeHeight)
                .padding(.bottom, 8)
        }
        .contentMargins(.top, headerHeight + 8, for: .scrollContent)
        .coordinateSpace(name: HomeDashboardCatalogueFade.space)
        .mask(alignment: .top) {
            VStack(spacing: 0) {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .white.opacity(0.12), location: 0.56),
                    .init(color: .white, location: 1)
                ], startPoint: .top, endPoint: .bottom)
                .frame(height: fadeHeight)
                Rectangle().fill(.white)
            }
        }
        .overlay(alignment: .top) {
            header()
                .padding(.top, 6)
                .padding(.bottom, 6)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
        }
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y <= -geometry.contentInsets.top + 1
        } action: { _, top in
            atTop = top
        }
        .simultaneousGesture(scroll)
    }
}

private struct HomeDriverProfileScrollFade: View {
    static let space = "home-driver-profile-results"
    let displayScale: CGFloat

    var height: CGFloat { 150 / max(1, displayScale) }

    var body: some View {
        LinearGradient(stops: [
            .init(color: .black, location: 0),
            .init(color: .black.opacity(0.56), location: 1.0 / 3),
            .init(color: .black.opacity(0.12), location: 2.0 / 3),
            .init(color: .clear, location: 1)
        ], startPoint: .top, endPoint: .bottom)
            .frame(height: height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct HomeDriverProfileScrollBlur: ViewModifier {
    let height: CGFloat
    var space = HomeDriverProfileScrollFade.space
    var bandTop: CGFloat = 0
    @State private var visibleBand: CGRect?

    private static let levels: [CGFloat] = [20, 13, 7, 3, 0]

    func body(content: Content) -> some View {
        let height = self.height
        let space = self.space
        let bandTop = self.bandTop
        return content
            .mask {
                if let visibleBand {
                    stripMask(in: visibleBand, level: Self.levels.count - 1)
                } else {
                    Rectangle().fill(.white)
                }
            }
            .overlay {
                if let visibleBand {
                    let step = height / CGFloat(Self.levels.count - 1)
                    ForEach(Self.levels.indices.dropLast(), id: \.self) { level in
                        let start = step * CGFloat(level - 1)
                        let end = step * CGFloat(level + 1)
                        if visibleBand.maxY > start, visibleBand.minY < end {
                            content.blur(radius: Self.levels[level])
                                .mask { stripMask(in: visibleBand, level: level) }
                                .blendMode(.plusLighter)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .compositingGroup()
            .onGeometryChange(for: CGRect?.self) { geometry in
                let frame = geometry.frame(in: .named(space))
                guard height > 0, frame.height > 0, frame.minY < bandTop + height,
                      frame.maxY > 0 else { return nil }
                return CGRect(x: 0, y: frame.minY - bandTop, width: 0, height: frame.height)
            } action: { visibleBand = $0 }
    }

    // Adjacent masks add up to one, so each horizontal pixel row blends two blur radii.
    private func stripMask(in frame: CGRect, level: Int) -> LinearGradient {
        let last = Self.levels.count - 1
        let step = height / CGFloat(last)
        let boundaries = (0...last).map { CGFloat($0) * step }
        let positions = [frame.minY] + boundaries.filter { frame.minY < $0 && $0 < frame.maxY } + [frame.maxY]
        let stops = positions.map { y in
            let index = min(CGFloat(last), max(0, y / step))
            let weight = max(0, 1 - abs(index - CGFloat(level)))
            return Gradient.Stop(color: .white.opacity(Double(weight)), location: (y - frame.minY) / frame.height)
        }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }
}

nonisolated private struct HomeDriverListSnap: ScrollTargetBehavior {
    static let cardSpacing: CGFloat = 6
    let count: Int

    static func cardHeight(emphasis: CGFloat) -> CGFloat {
        HomeCircuitListSnap.pitch - cardSpacing + 60 * emphasis
    }

    static func emphasis(for index: Int, at position: CGFloat) -> CGFloat {
        max(0, 1 - abs(CGFloat(index) - position))
    }

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard count > 0 else { return }
        HomeCircuitListSnap(count: count).updateTarget(&target, context: context)
    }
}

private struct HomeDriverCard: View {
    let driver: HomeDriverArchive.Driver
    let archive: HomeDriverArchive
    let media: HomeDriverMedia
    let subtitle: String
    let teams: [String]
    let badge: String?
    let emphasis: CGFloat

    var body: some View {
        let country = driver.countryCode.lowercased()
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                if let badge {
                    Text(badge).font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: driver.name)
                    .font(.system(size: 17 + 4 * emphasis, weight: .medium))
                    .lineLimit(2)
                if teams.isEmpty || emphasis == 1 {
                    Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if !teams.isEmpty {
                    HomeDriverTeamLine(teams: teams, archive: archive, media: media)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HomeDriverArtwork(driver: driver, portrait: media.portraits[driver.id], flag: media.flags[country])
                .frame(width: 92 + 25 * emphasis)
                .accessibilityHidden(true)
        }
        .padding(.leading, 12)
        .foregroundStyle(.primary)
        .frame(height: HomeDriverListSnap.cardHeight(emphasis: emphasis))
        .clipShape(RoundedRectangle(cornerRadius: 16 + 10 * emphasis))
        .modifier(HomeGlass(radius: 16 + 10 * emphasis))
        .contentShape(Rectangle())
    }
}

private struct HomeDriverTeamLine: View {
    let teams: [String]
    let archive: HomeDriverArchive
    let media: HomeDriverMedia

    var body: some View {
        let ordered = teams.sorted { left, right in
            return (archive.constructors[left] ?? left) < (archive.constructors[right] ?? right)
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ForEach(ordered, id: \.self) { team in teamLabel(team) }
            }
            .fixedSize(horizontal: true, vertical: false)
            if let team = ordered.first {
                HStack(spacing: 4) {
                    teamLabel(team)
                    if ordered.count > 1 {
                        Text("+\(ordered.count - 1)")
                            .fixedSize()
                    }
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ordered.compactMap { archive.constructors[$0] }.joined(separator: ", "))
    }

    private func teamLabel(_ team: String) -> some View {
        HStack(spacing: 4) {
            if let asset = media.teamLogos?[team], let logo = asset.image {
                Image(uiImage: logo).resizable().scaledToFit()
                    .frame(width: 20, height: 13)
                    .shadow(color: asset.glow?.opacity(0.82) ?? .clear, radius: 1.4, x: 0, y: 0)
                    .shadow(color: asset.glow?.opacity(0.36) ?? .clear, radius: 2.7, x: 0, y: 0)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "flag.checkered")
                    .font(.system(size: 9, weight: .medium))
                    .frame(width: 16, height: 13)
                    .accessibilityHidden(true)
            }
            Text(verbatim: archive.constructors[team] ?? team).lineLimit(1)
        }
    }
}

private struct HomeDriverCareerTimeline: View {
    struct SeasonMarker {
        let year: Int
        let constructors: [String]
        let championshipPosition: Int?
    }

    let seasons: [SeasonMarker]
    let grandsPrix: [Int: Int]
    let media: HomeDriverMedia
    let isEngine: Bool
    @Binding var selection: Int?

    init(markers: [SeasonMarker], grandsPrix: [Int: Int], media: HomeDriverMedia,
         isEngine: Bool = false, selection: Binding<Int?>) {
        seasons = markers
        self.grandsPrix = grandsPrix
        self.media = media
        self.isEngine = isEngine
        _selection = selection
    }

    init(seasons: [HomeDriverArchive.Season], grandsPrix: [Int: Int], media: HomeDriverMedia, selection: Binding<Int?>) {
        self.init(markers: seasons.map {
            SeasonMarker(year: $0.year, constructors: $0.constructors,
                         championshipPosition: $0.championshipWon ? 1 : $0.positionText.flatMap { Int($0) })
        }, grandsPrix: grandsPrix, media: media, selection: selection)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOrigin: Double?
    @State private var position: Double?
    @State private var hovered: Int?
    @State private var motion: Coast?

    private typealias Pan = HomeLapTimesChart.PanMotion

    private struct Coast {
        let outgoing: Pan
        let recoil: Pan?
        let year: Int?
        let pulse: Bool
        var finish: Date {
            let last = recoil ?? outgoing
            return last.startedAt.addingTimeInterval(last.duration)
        }

        func position(at date: Date) -> Double {
            if let recoil, date >= recoil.startedAt { return recoil.position(at: date) }
            return outgoing.position(at: date)
        }
    }

    private struct Career {
        let years: [Int]
        let changes: [Int: [String]]
        let podiums: [Int: Int]

        init(seasons: [SeasonMarker], showFullBranding: Bool) {
            let sorted = seasons.sorted { $0.year < $1.year }
            years = sorted.map(\.year)
            var previous = Set<String>()
            var changes: [Int: [String]] = [:]
            var podiums: [Int: Int] = [:]
            for season in sorted {
                if showFullBranding, Set(season.constructors) != previous {
                    changes[season.year] = season.constructors
                } else {
                    let newTeams = season.constructors.filter { !previous.contains($0) }
                    if !newTeams.isEmpty { changes[season.year] = newTeams }
                }
                previous = Set(season.constructors)
                if let place = season.championshipPosition,
                   (1...3).contains(place) {
                    podiums[season.year] = place
                }
            }
            self.changes = changes
            self.podiums = podiums
        }

        func landing(for throwTarget: Double, from origin: Double) -> Double {
            // If inertia ends in an inactive stretch, carry it to the first season beyond it.
            for (before, after) in zip(years, years.dropFirst()) where after - before > 1 {
                let start = Double(before)
                let end = Double(after)
                if throwTarget > origin, start < throwTarget, throwTarget < end { return end }
                if throwTarget < origin, start < throwTarget, throwTarget < end { return start }
            }
            return throwTarget
        }
    }

    var body: some View {
        let career = Career(seasons: seasons, showFullBranding: isEngine)
        if let first = career.years.first, let last = career.years.last {
            let count = min(5, last - first + 1)
            let initial = Double(selection ?? first)
            HStack(spacing: 10) {
                VStack(spacing: 2) {
                    GeometryReader { geometry in
                        let slot = max(1, (geometry.size.width - 2) / CGFloat(count))
                        let schedule = AnimationTimelineSchedule.animation(minimumInterval: 1.0 / 60, paused: motion == nil)
                        SwiftUI.TimelineView(schedule) { frame in
                            let raw = motion?.position(at: frame.date) ?? position ?? initial
                            let edge = clamp(raw, first: first, last: last)
                            let start = reduceMotion ? edge : edge + Pan.resisted(raw - edge, length: Double(count))
                            VStack(spacing: 2) {
                                HomeDriverCareerTicks(center: start, count: count, first: first, last: last,
                                                      available: Set(career.years), grandsPrix: grandsPrix,
                                                      changes: career.changes, podiums: career.podiums,
                                                      media: media, isEngine: isEngine)
                                    .frame(height: 54)
                                    .mask {
                                        LinearGradient(stops: [.init(color: .clear, location: 0),
                                                               .init(color: .white, location: 0.12),
                                                               .init(color: .white, location: 0.88),
                                                               .init(color: .clear, location: 1)],
                                                       startPoint: .leading, endPoint: .trailing)
                                    }
                                    .overlay {
                                        Capsule()
                                            .fill(.white.opacity(selection == nil ? 0.38 : 0.92))
                                            .frame(width: 1.5, height: 26)
                                            .offset(y: -2)
                                            .allowsHitTesting(false)
                                    }
                                timelineYears(first: first, last: last, center: start,
                                              slot: slot, available: career.years)
                                    .frame(height: 14)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if dragOrigin == nil {
                                    let current = motion?.position(at: .now) ?? position ?? initial
                                    position = current
                                    motion = nil
                                    dragOrigin = current
                                }
                                let origin = dragOrigin ?? initial
                                let moved = first != last && abs(value.translation.width) >= 3
                                let raw = moved ? origin - Double(value.translation.width / slot) : origin
                                if moved { position = raw }
                                let edge = clamp(raw, first: first, last: last)
                                guard moved else { return }
                                let candidate = year(at: edge, first: first, last: last)
                                guard hovered != candidate else { return }
                                hovered = candidate
                                if career.years.contains(candidate) { select(candidate, pulse: true) }
                            }
                            .onEnded { value in
                                let origin = dragOrigin ?? initial
                                let moved = first != last && abs(value.translation.width) >= 3
                                let raw = moved ? origin - Double(value.translation.width / slot) : position ?? origin
                                let edge = clamp(raw, first: first, last: last)
                                let projectedTravel = value.translation.width - value.predictedEndTranslation.width
                                let prediction = Double(projectedTravel / slot)
                                let momentum = moved && raw == edge
                                    ? min(5, max(-5, prediction * 0.65)) : 0
                                let isThrow = moved && raw == edge && abs(projectedTravel) >= 44
                                let projected = isThrow ? career.landing(for: raw + momentum, from: edge) : raw + momentum
                                let targetEdge = clamp(projected, first: first, last: last)
                                let offset = Double((value.location.x - geometry.size.width / 2) / slot)
                                let releasedOnGap = moved && !career.years.contains(year(at: edge, first: first, last: last))
                                let landing = releasedOnGap && !isThrow ? edge : targetEdge
                                let focus = moved ? landing : edge + offset
                                let bounds = (Double(first) - 0.5)...(Double(last) + 0.5)
                                if !moved && !bounds.contains(focus) {
                                    dragOrigin = nil
                                    hovered = nil
                                    settle(from: raw, projected: raw, edge: edge, target: edge,
                                           count: count, year: selection, pulse: false)
                                    return
                                }
                                let candidate = year(at: focus, first: first, last: last)
                                let onGap = !career.years.contains(candidate)
                                let nearest = career.years.min { left, right in
                                    let a = abs(Double(left) - focus), b = abs(Double(right) - focus)
                                    if a != b { return a < b }
                                    return value.translation.width > 0 ? left < right : left > right
                                } ?? first
                                let target = Double(nearest)
                                dragOrigin = nil
                                hovered = nil
                                settle(from: raw, projected: releasedOnGap && !isThrow && raw == edge ? edge : projected,
                                       edge: landing, target: target,
                                       count: count, year: nearest, pulse: !onGap)
                            })
                    }
                    .frame(height: 70)
                }
                .opacity(selection == nil ? 0.42 : 1)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selection == nil)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Saisons disputées")
                .accessibilityValue(selection.map { String($0) } ?? "Total")
                .accessibilityAdjustableAction { direction in
                    let next: Int?
                    switch direction {
                    case .increment: next = selection.flatMap { current in career.years.first { $0 > current } }
                    case .decrement: next = selection.map { current in career.years.last { $0 < current } ?? current } ?? last
                    @unknown default: return
                    }
                    motion = nil
                    select(next, pulse: true)
                    if let next { position = Double(next) }
                }
                Button {
                    if let motion { position = motion.recoil?.end ?? motion.outgoing.end }
                    motion = nil
                    select(nil, pulse: true)
                } label: {
                    Text("Total")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(.white.opacity(selection == nil ? 0.15 : 0), in: Capsule())
                        .modifier(HomeGlass(radius: 17))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == nil ? .isSelected : [])
            }
            .task(id: motion?.outgoing.startedAt) {
                guard let motion else { return }
                do { try await Task.sleep(for: .seconds(max(0, motion.finish.timeIntervalSinceNow))) }
                catch { return }
                guard !Task.isCancelled, self.motion?.outgoing.startedAt == motion.outgoing.startedAt else { return }
                position = motion.recoil?.end ?? motion.outgoing.end
                select(motion.year, pulse: motion.pulse)
                self.motion = nil
            }
        }
    }

    private func timelineYears(first: Int, last: Int, center: Double, slot: CGFloat, available: [Int]) -> some View {
        Canvas { context, size in
            let focused = hovered ?? selection
            var bounds: [CGRect] = []
            for year in first == last ? [first] : [first, last] {
                let colour: Color = year == focused ? .primary : .secondary
                let label = context.resolve(Text(String(year)).font(.caption2.monospacedDigit()).foregroundColor(colour))
                let width = label.measure(in: size).width
                let middle = size.width / 2 + CGFloat(Double(year) - center) * slot
                let x = max(width / 2, min(size.width - width / 2, middle))
                context.draw(label, at: CGPoint(x: x, y: size.height / 2))
                bounds.append(CGRect(x: x - width / 2 - 3, y: 0, width: width + 6, height: size.height))
            }
            if let focused, focused != first, focused != last {
                let colour: Color = available.contains(focused) ? .primary : .secondary
                let label = context.resolve(Text(String(focused)).font(.caption2.monospacedDigit()).foregroundColor(colour))
                let width = label.measure(in: size).width
                let frame = CGRect(x: (size.width - width) / 2, y: 0, width: width, height: size.height)
                if !bounds.contains(where: { $0.intersects(frame) }) {
                    context.draw(label, at: CGPoint(x: frame.midX, y: size.height / 2))
                }
            }
        }
    }

    private func settle(from raw: Double, projected: Double, edge: Double, target: Double,
                        count: Int, year: Int?, pulse: Bool) {
        let now = Date.now
        if reduceMotion || (abs(projected - raw) < 0.02 && abs(target - raw) < 0.02) {
            motion = nil
            position = target
            select(year, pulse: pulse)
            return
        }
        if raw != edge && raw == projected {
            let rebound = Pan(startedAt: now, start: raw, end: edge, duration: 0.32,
                              elasticLength: Double(count))
            let snap = target == edge ? nil : Pan(startedAt: now.addingTimeInterval(0.32),
                                                  start: edge, end: target, duration: 0.17)
            motion = Coast(outgoing: rebound, recoil: snap, year: year, pulse: pulse)
        } else if projected != edge {
            let stretch = edge + min(0.85, max(-0.85, (projected - edge) * 0.55))
            let duration = min(0.44, max(0.12, abs(stretch - raw) * 0.13))
            let outgoing = Pan(startedAt: now, start: raw, end: stretch, duration: duration)
            let recoil = Pan(startedAt: now.addingTimeInterval(duration), start: stretch, end: target, duration: 0.32)
            motion = Coast(outgoing: outgoing, recoil: recoil, year: year, pulse: pulse)
        } else {
            let duration = min(0.60, max(0.16, abs(target - raw) * 0.14))
            motion = Coast(outgoing: Pan(startedAt: now, start: raw, end: target, duration: duration),
                           recoil: nil, year: year, pulse: pulse)
        }
    }

    private func year(at position: Double, first: Int, last: Int) -> Int {
        min(last, max(first, Int(position.rounded())))
    }

    private func clamp(_ start: Double, first: Int, last: Int) -> Double {
        min(Double(last), max(Double(first), start))
    }

    private func select(_ year: Int?, pulse: Bool) {
        guard selection != year else { return }
        if pulse { HomeHaptics.tick() }
        selection = year
    }
}

private struct HomeDriverCareerTicks: View {
    let center: Double
    let count: Int
    let first: Int
    let last: Int
    let available: Set<Int>
    let grandsPrix: [Int: Int]
    let changes: [Int: [String]]
    let podiums: [Int: Int]
    let media: HomeDriverMedia
    let isEngine: Bool

    var body: some View {
        Canvas { context, size in
            let slot = (size.width - 2) / CGFloat(count)
            let baseline = size.height / 2 + 6
            let start = center - Double(count - 1) / 2
            let from = max(first, Int(start.rounded(.down)))
            let to = min(last, Int((start + Double(count)).rounded(.up)) - 1)
            guard slot > 0, from <= to else { return }
            for year in from...to {
                let left = 1 + CGFloat(Double(year) - start) * slot
                let raced = available.contains(year)
                let colour = Color.white.opacity(raced ? 0.59 : 0.19)
                let height: CGFloat = 16
                let boundary = CGRect(x: left - 0.75, y: baseline - height, width: 1.5, height: height)
                context.fill(Path(roundedRect: boundary, cornerRadius: 0.75), with: .color(colour))
                if year == last {
                    let end = CGRect(x: left + slot - 0.75, y: baseline - 16, width: 1.5, height: 16)
                    context.fill(Path(roundedRect: end, cornerRadius: 0.75), with: .color(colour))
                }
                let races = grandsPrix[year] ?? 0
                if races > 0 {
                    let step = slot / CGFloat(races + 1)
                    for race in 1...races {
                        let x = left + CGFloat(race) * step
                        let rect = CGRect(x: x - 0.4, y: baseline - 7, width: min(0.85, step * 0.7), height: 7)
                        context.fill(Path(rect), with: .color(colour.opacity(0.68)))
                    }
                }
                let teams = changes[year] ?? []
                let rank = podiums[year]
                let pitch = min(17, max(3, (slot - 2) / CGFloat(max(1, teams.count))))
                let center = left + slot / 2
                let origin = center - CGFloat(teams.count - 1) * pitch / 2
                for (index, team) in teams.enumerated() {
                    let point = CGPoint(x: origin + CGFloat(index) * pitch, y: 9)
                    if let asset = (isEngine ? media.engineLogos?[team] : nil) ?? media.teamLogos?[team],
                       let logo = asset.image {
                        let scale = min((pitch - 1) / max(1, logo.size.width), 13 / max(1, logo.size.height))
                        let width = logo.size.width * scale, height = logo.size.height * scale
                        let rect = CGRect(x: point.x - width / 2, y: point.y - height / 2,
                                          width: width, height: height)
                        let image = Image(uiImage: logo)
                        if let glow = asset.glow {
                            context.drawLayer { layer in
                                layer.addFilter(.shadow(color: glow.opacity(0.82), radius: 1.4, x: 0, y: 0))
                                layer.draw(image, in: rect)
                            }
                        } else {
                            context.draw(image, in: rect)
                        }
                    } else {
                        let side = min(11, pitch - 1)
                        let flag = context.resolve(Image(systemName: "flag.checkered").symbolRenderingMode(.monochrome))
                        context.draw(flag, in: CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side))
                    }
                }
                if let rank {
                    let colour: Color = rank == 1 ? .yellow : rank == 2 ? Color(white: 0.80)
                        : Color(red: 0.85, green: 0.55, blue: 0.32)
                    let point = CGPoint(x: center, y: baseline + 12)
                    var trophy = context.resolve(Image(systemName: "trophy.fill").symbolRenderingMode(.monochrome))
                    trophy.shading = .color(colour)
                    let side = min(13, slot - 2)
                    context.draw(trophy, in: CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side))
                }
            }
        }
        .clipped()
    }
}

private enum HomeDriverGraph: String, CaseIterable, Sendable {
    case points = "Évolution des points"
    case wins = "Victoires"
    case podiums = "Podiums"
    case poles = "Poles / positions sur la grille"
    case finishes = "Positions à l’arrivée"
    case gains = "Places gagnées"
    case reliability = "Abandons"
    case championship = "Classement au championnat"
    case starts = "Départs par saison"
    case pace = "Médiane des tours · LiveTiming"
    case pit = "Temps d’arrêt · LiveTiming"

    var usesLiveTiming: Bool { self == .pace || self == .pit }
    var alwaysBySeason: Bool { self == .championship || self == .starts }

    var seasonResultMetric: HomeDriverMetric? {
        switch self {
        case .finishes: return .averageFinish
        case .gains: return .gains
        case .reliability: return .retirements
        default: return nil
        }
    }

    func seasonValue(_ season: HomeDriverArchive.Season, history: HomeDriverSportingHistory?) -> Double? {
        switch self {
        case .points: return season.totalPoints
        case .starts: return Double(season.totalRaceStarts)
        case .championship: return season.positionText.flatMap(Double.init)
        case .wins: return Double(season.totalRaceWins)
        case .podiums: return Double(season.totalPodiums)
        case .poles: return Double(season.totalPolePositions)
        default: return seasonResultMetric.flatMap { history?.numeric($0, year: season.year) }
        }
    }

    func raceValue(_ entry: HomeDriverArchive.Participation) -> Double? {
        let race = entry.sessions[.race]?.first(where: HomeDriverSportingHistory.isStart)
        let finish = HomeDriverSportingHistory.versusRank(entry, session: .race)
        let grid = entry.sessions[.grid]?.compactMap(\.positionNumber).filter { $0 > 0 }.min()
        switch self {
        case .points:
            let results = (entry.sessions[.race] ?? []) + (entry.sessions[.sprint] ?? [])
            return results.contains(where: HomeDriverSportingHistory.isStart)
                ? results.reduce(0) { $0 + ($1.points ?? 0) } : nil
        case .wins: return race.map { _ in finish == 1 ? 1 : 0 }
        case .podiums: return race.map { _ in (finish ?? Int.max) <= 3 ? 1 : 0 }
        case .poles: return grid.map { Double($0) }
        case .finishes: return finish.map { Double($0) }
        case .gains:
            guard let grid, let finish else { return nil }
            return Double(grid - finish)
        case .reliability: return race.map { finish == nil && ($0.positionText == "DNF" || $0.reasonRetired != nil) ? 1 : 0 }
        default: return nil
        }
    }
}

private enum HomeDriverTelemetryCard: String, CaseIterable, Sendable {
    case bestStop = "Arrêt le plus rapide"
    case medianStop = "Arrêt médian"
    case bestLap = "Meilleur tour en course"
    case medianLap = "Meilleure médiane en course"

    var usesStops: Bool { self == .bestStop || self == .medianStop }
}

private struct HomeDriverWidget: Codable, Identifiable, Sendable {
    let id: String
    var width: Int
    var height: Int
    var halfRows: Int?
    var anchor: HomeDriverDashboardAnchor?
    var opponents: [String: [String]]?
    var versusEnabled: [String: Bool]?
    var instanceID: String?
    var commonYearsOnly: [String: Bool]?

    var key: String { instanceID ?? id }

    init(id: String, width: Int? = nil, height: Int? = nil) {
        self.id = id
        self.width = width ?? Self.minimumWidth(id)
        self.height = height ?? Self.minimumHeight(id)
    }

    init(_ metric: HomeDriverMetric) { self.init(id: "metric:" + metric.rawValue) }

    var metric: HomeDriverMetric? { id.hasPrefix("metric:") ? HomeDriverMetric(rawValue: String(id.dropFirst(7))) : nil }
    var graph: HomeDriverGraph? { id.hasPrefix("graph:") ? HomeDriverGraph(rawValue: String(id.dropFirst(6))) : nil }
    var telemetry: HomeDriverTelemetryCard? {
        id.hasPrefix("telemetry:") ? HomeDriverTelemetryCard(rawValue: String(id.dropFirst(10))) : nil
    }
    var requiresLiveTiming: Bool { telemetry != nil || graph?.usesLiveTiming == true }
    var supportsVersus: Bool { metric != nil || graph != nil || telemetry != nil || id == "races" }
    var title: String { metric?.displayTitle ?? graph?.rawValue ?? telemetry?.rawValue ?? "Grands Prix" }
    var span: Int { max(Self.minimumWidth(id), [2, 3, 4, 6].contains(width) ? width : 6) }
    var heightUnits: Int { min(8, max(Self.minimumHeight(id) * 2, halfRows ?? (min(4, max(1, height)) * 2))) }

    static func minimumWidth(_ id: String) -> Int {
        if id == "team:roster" || id == "races" || id == "metric:" + HomeDriverMetric.duels.rawValue { return 6 }
        if id.hasPrefix("team:graph") || id == "team:circuit" || id == "team:affiliations" || id.hasPrefix("graph:") || id == "metric:" + HomeDriverMetric.circuit.rawValue { return 3 }
        return 2
    }

    static func minimumHeight(_ id: String) -> Int {
        if id.hasPrefix("team:graph") || id == "team:circuit" || id == "team:roster" || id.hasPrefix("graph:") || id == "races" || id == "metric:" + HomeDriverMetric.circuit.rawValue
            || id == "metric:" + HomeDriverMetric.duels.rawValue { return 2 }
        return 1
    }

    static let catalogue = HomeDriverMetric.allCases.map { Self($0) }
        + HomeDriverGraph.allCases.map { Self(id: "graph:" + $0.rawValue) }
        + HomeDriverTelemetryCard.allCases.map { Self(id: "telemetry:" + $0.rawValue) }
        + [Self(id: "races")]

    static let defaults: [Self] = {
        let rows: [[HomeDriverMetric]] = [
            [.titles, .seasons, .rank], [.starts, .wins, .podiums], [.poles, .fastest, .slams],
            [.points, .standings, .modern], [.winRate, .podiumRate, .poleRate], [.pointsRate, .laps],
            [.sprints, .sprintWins, .driverOfDay], [.circuit], [.retirements, .scoringFinishes],
            [.averageGrid, .averageFinish, .gains], [.duels]
        ]
        return [Self(id: "graph:" + HomeDriverGraph.points.rawValue, width: 6)] + rows.flatMap { row in
            row.map { Self(id: "metric:" + $0.rawValue, width: 6 / row.count) }
        } + [Self(id: "races")]
    }()
}

private struct HomeDriverVersusStyle: Equatable {
    let colour: Color
    var dash: [CGFloat] = []
}

private struct HomeChartInspectionGesture: ViewModifier {
    let update: (CGFloat) -> Void
    let finish: () -> Void

    func body(content: Content) -> some View {
        content
            .gesture(HomeChartHorizontalPan(update: update, finish: finish))
            .simultaneousGesture(SpatialTapGesture().onEnded { value in
                update(value.location.x)
                finish()
            })
    }
}

private struct HomeChartHorizontalPan: UIGestureRecognizerRepresentable {
    let update: (CGFloat) -> Void
    let finish: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed:
            update(context.converter.location(in: .local).x)
        case .ended, .cancelled:
            finish()
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let travel = pan.translation(in: pan.view)
            return abs(travel.x) > abs(travel.y)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let scroll = otherGestureRecognizer.view as? UIScrollView else { return false }
            return otherGestureRecognizer === scroll.panGestureRecognizer
        }
    }
}

private enum HomeProfileChartAxis {
    // Keep the axis inside the viewport through the scroll mask and the graph animation.
    static let ordinateWidth: CGFloat = 46

    struct YearTick {
        let year: Int
        let fraction: CGFloat
    }

    static func yearTicks(_ labels: [String], width: CGFloat, spacing: CGFloat) -> [YearTick] {
        let years = labels.compactMap { Int($0) }
        guard years.count == labels.count, let first = years.first, let last = years.last else { return [] }
        if years.count == 1 { return [YearTick(year: first, fraction: 0.5)] }
        guard last > first, zip(years, years.dropFirst()).allSatisfy({ $0.0 < $0.1 }) else { return [] }
        let end = CGFloat(years.count - 1)
        let minGap = max(1, spacing)
        let intervals = max(1, Int(width / minGap))
        let minimumStep = max(1, (last - first + intervals - 1) / intervals)
        for step in minimumStep...(last - first) {
            var high = 1
            var ticks: [YearTick] = []
            for year in stride(from: first, through: last, by: step) {
                while years[high] < year { high += 1 }
                let offset = CGFloat(year - years[high - 1]) / CGFloat(years[high] - years[high - 1])
                let fraction = (CGFloat(high - 1) + offset) / end
                ticks.append(YearTick(year: year, fraction: fraction))
            }
            if zip(ticks, ticks.dropFirst()).allSatisfy({ ($0.1.fraction - $0.0.fraction) * width >= minGap - 0.01 }) {
                return ticks
            }
        }
        return [YearTick(year: first, fraction: 0)]
    }

    static func fittedLabel(_ label: String, in context: GraphicsContext, size: CGSize,
                            fontSize: CGFloat, maxWidth: CGFloat,
                            monospaced: Bool = false) -> GraphicsContext.ResolvedText {
        func resolve(at pointSize: CGFloat) -> GraphicsContext.ResolvedText {
            let font = Font.system(size: pointSize)
            return context.resolve(Text(verbatim: label).font(monospaced ? font.monospaced() : font)
                .foregroundColor(.secondary))
        }
        let resolved = resolve(at: fontSize)
        let width = resolved.measure(in: size).width
        guard width > maxWidth else { return resolved }
        return resolve(at: fontSize * maxWidth / width)
    }

    static func flag(_ label: String, in context: GraphicsContext, size: CGSize,
                     slotWidth: CGFloat) -> GraphicsContext.ResolvedText {
        let fontSize = min(14, max(1, slotWidth - 1))
        return fittedLabel(label, in: context, size: size, fontSize: fontSize,
                           maxWidth: max(1, slotWidth - 1))
    }
}

private struct HomeDriverDashboardGraph: View {
    struct Sample {
        let label: String
        let value: Double?
        var colour: Color? = nil
    }

    struct Series: Equatable {
        let id: String
        let colour: Color
        let values: [Double?]
        let styles: [HomeDriverVersusStyle]
    }

    let samples: [Sample]
    let colour: Color
    var opponents: [Series] = []
    var lowerIsBetter = false
    var byGrandPrix = false
    var primaryID = ""
    var noDataMessage = "Données indisponibles"
    var selectedIndex: Int? = nil
    var fullWidth = false
    var percentages = false

    static func plotInsets(for width: CGFloat, fullWidth: Bool, byGrandPrix: Bool) -> (left: CGFloat, right: CGFloat) {
        if fullWidth {
            return (byGrandPrix ? 10 : 13, HomeProfileChartAxis.ordinateWidth)
        }
        return (14, min(52, max(30, width * 0.14)))
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion: Motion?

    private struct Plot: Equatable {
        let series: [Series]
        let minimum: Double
        let maximum: Double

        var count: Int { series.reduce(0) { $0 + $1.values.compactMap { $0 }.count } }

        func curves() -> [Curve] {
            series.map { line in
                let last = max(1, line.values.count - 1)
                let points = line.values.enumerated().map { index, value -> Vertex? in
                    guard let value else { return nil }
                    let style = line.styles.indices.contains(index) ? line.styles[index] : .init(colour: line.colour)
                    return Vertex(x: line.values.count == 1 ? 0.5 : CGFloat(index) / CGFloat(last),
                                  value: value, style: style, opacity: 1)
                }
                return Curve(id: line.id, points: points)
            }
        }
    }

    private struct Vertex {
        let x: CGFloat
        let value: Double
        let style: HomeDriverVersusStyle
        var opacity: Double
        var lineOpacity = 1.0

        func moved(to target: Self, fraction: Double) -> Self {
            Vertex(x: x + (target.x - x) * CGFloat(fraction),
                   value: value + (target.value - value) * fraction,
                   style: .init(colour: style.colour.mix(with: target.style.colour, by: fraction),
                                dash: fraction < 0.5 ? style.dash : target.style.dash),
                   opacity: opacity + (target.opacity - opacity) * fraction,
                   lineOpacity: lineOpacity + (target.lineOpacity - lineOpacity) * fraction)
        }
    }

    private struct Curve {
        let id: String
        let points: [Vertex?]

        var hasData: Bool { points.contains { $0 != nil } }

        func reveal(_ fraction: Double) -> Self {
            let existing = points.compactMap { $0 }
            guard let first = existing.first, let last = existing.last else { return self }
            let end = first.x + (last.x - first.x) * CGFloat(fraction)
            var visible: [Vertex?] = []
            var previous: Vertex?
            for point in points {
                if let point, point.x > end {
                    if let previous, previous.x < end {
                        let progress = Double((end - previous.x) / (point.x - previous.x))
                        visible.append(previous.moved(to: point, fraction: progress))
                    }
                    break
                }
                visible.append(point)
                previous = point
            }
            return Curve(id: id, points: visible)
        }

        func faded(_ fraction: Double) -> Self {
            Curve(id: id, points: points.map { point in
                guard var point else { return nil }
                point.opacity *= fraction
                point.lineOpacity *= fraction
                return point
            })
        }

        func morph(to target: Self, fraction: Double) -> Self {
            let count = max(points.count, target.points.count)
            let from = alignedVertices(count: count)
            let to = target.alignedVertices(count: count)
            let vertices = zip(from, to).map { start, end -> Vertex? in
                if let start, let end { return start.moved(to: end, fraction: fraction) }
                if var start {
                    start.opacity *= 1 - fraction
                    start.lineOpacity *= 1 - fraction
                    return start
                }
                if var end {
                    end.opacity *= fraction
                    end.lineOpacity *= fraction
                    return end
                }
                return nil
            }
            return Curve(id: id, points: vertices)
        }

        private func alignedVertices(count: Int) -> [Vertex?] {
            let last = max(1, count - 1)
            let slots = points.indices.map { Int((Double($0 * last) / Double(max(1, points.count - 1))).rounded()) }
            let verticesBySlot = Dictionary(uniqueKeysWithValues: zip(slots, points))
            return (0..<count).map { index in
                if let point = verticesBySlot[index] { return point }
                guard let upper = slots.firstIndex(where: { $0 > index }), upper > 0,
                      let left = points[upper - 1], let right = points[upper] else { return nil }
                let fraction = Double(index - slots[upper - 1]) / Double(slots[upper] - slots[upper - 1])
                var interpolated = left.moved(to: right, fraction: fraction)
                interpolated.opacity = 0
                return interpolated
            }
        }
    }

    private struct Motion {
        static let duration = 0.55
        let began: Date
        let start: [Curve]
        let end: [Curve]
        let minimum: Double
        let maximum: Double
        let destination: Plot

        func fraction(at date: Date) -> Double {
            min(1, max(0, date.timeIntervalSince(began) / Self.duration))
        }

        func frame(at date: Date) -> (curves: [Curve], minimum: Double, maximum: Double) {
            let elapsed = fraction(at: date)
            if elapsed >= 1 { return (end, destination.minimum, destination.maximum) }
            let t = elapsed * elapsed * (3 - 2 * elapsed)
            let previous = Dictionary(uniqueKeysWithValues: start.map { ($0.id, $0) })
            let current = Dictionary(uniqueKeysWithValues: end.map { ($0.id, $0) })
            let outgoing = start.filter { $0.hasData && current[$0.id]?.hasData != true }
                .map { $0.faded(1 - t) }
            let incoming = end.filter(\.hasData).map { curve in
                guard let old = previous[curve.id], old.hasData else { return curve.reveal(elapsed) }
                return old.morph(to: curve, fraction: t)
            }
            return (outgoing + incoming, minimum + (destination.minimum - minimum) * t,
                    maximum + (destination.maximum - maximum) * t)
        }
    }

    private var plot: Plot {
        let allSeries = [Series(id: primaryID, colour: colour, values: samples.map(\.value),
                                styles: samples.map { .init(colour: $0.colour ?? colour) })] + opponents
        let values = allSeries.flatMap { $0.values.compactMap { $0 } }
        let minimum = lowerIsBetter ? (values.min() ?? 0) : min(0, values.min() ?? 0)
        let range = percentages ? 0.01 : 1.0
        return Plot(series: allSeries, minimum: minimum, maximum: max(minimum + range, values.max() ?? 1))
    }

    var body: some View {
        let plot = plot
        graph(plot)
            .onChange(of: plot) { previous, next in
                guard !reduceMotion else { motion = nil; return }
                let now = Date.now
                let visible = motion?.frame(at: now)
                motion = Motion(began: now, start: visible?.curves ?? previous.curves(), end: next.curves(),
                                minimum: visible?.minimum ?? previous.minimum,
                                maximum: visible?.maximum ?? previous.maximum, destination: next)
            }
            .task(id: motion?.began) {
                guard let began = motion?.began else { return }
                do { try await Task.sleep(for: .seconds(Motion.duration)) } catch { return }
                if !Task.isCancelled, motion?.began == began { motion = nil }
            }
    }

    @ViewBuilder
    private func graph(_ destination: Plot) -> some View {
        if destination.count == 0 && motion == nil {
            Text(noDataMessage).font(.caption).foregroundStyle(.secondary)
        } else {
            SwiftUI.TimelineView(.animation(paused: motion == nil)) { timeline in
                let frame = motion?.frame(at: timeline.date) ?? (curves: destination.curves(), minimum: destination.minimum, maximum: destination.maximum)
                Canvas { context, size in
                    guard size.width > 36, size.height > 27 else { return }
                    let minimum = frame.minimum
                    let maximum = frame.maximum
                    let ticks = (0...3).map { minimum + Double($0) * (maximum - minimum) / 3 }
                    let (left, right) = Self.plotInsets(for: size.width, fullWidth: fullWidth, byGrandPrix: byGrandPrix)
                    let tickLabels = ticks.map { tick in
                        let label = percentages ? tick.formatted(.percent.precision(.fractionLength(0...1)))
                            : tick.formatted(.number.precision(.fractionLength(0...1)))
                        return HomeProfileChartAxis.fittedLabel(label, in: context, size: size,
                                                                fontSize: 9, maxWidth: right - (fullWidth ? 10 : 5),
                                                                monospaced: true)
                    }
                    let plot = CGRect(x: left, y: 8, width: max(1, size.width - left - right), height: size.height - 26)
                    func y(_ value: Double) -> CGFloat {
                        let ratio = (value - minimum) / (maximum - minimum)
                        return plot.minY + plot.height * CGFloat(lowerIsBetter ? ratio : 1 - ratio)
                    }
                    for step in 0...3 {
                        let value = ticks[step]
                        let ordinate = y(value)
                        let line = Path { path in
                            path.move(to: CGPoint(x: plot.minX, y: ordinate))
                            path.addLine(to: CGPoint(x: plot.maxX, y: ordinate))
                        }
                        context.stroke(line, with: .color(.white.opacity(0.16)), lineWidth: 0.5)
                        let labelX = plot.maxX + (fullWidth ? 4 : 3)
                        context.draw(tickLabels[step], at: CGPoint(x: labelX, y: ordinate), anchor: .leading)
                    }
                    let pitch = plot.width / CGFloat(max(1, samples.count - 1))
                    func abscissa(_ index: Int) -> CGFloat {
                        samples.count == 1 ? plot.midX : plot.minX + CGFloat(index) * pitch
                    }
                    if let selectedIndex, samples.indices.contains(selectedIndex) {
                        let x = abscissa(selectedIndex)
                        let marker = Path { path in
                            path.move(to: CGPoint(x: x, y: plot.minY))
                            path.addLine(to: CGPoint(x: x, y: plot.maxY))
                        }
                        context.stroke(marker, with: .color(.white.opacity(0.40)),
                                       style: StrokeStyle(lineWidth: 0.7, dash: [3, 3]))
                    }
                    if fullWidth && byGrandPrix {
                        let flagWidth = min(pitch, 2 * left)
                        for (index, sample) in samples.enumerated() {
                            let flag = HomeProfileChartAxis.flag(sample.label, in: context, size: size, slotWidth: flagWidth)
                            context.draw(flag, at: CGPoint(x: abscissa(index), y: plot.maxY + 12))
                        }
                    } else if !byGrandPrix {
                        let labels = samples.map(\.label)
                        let years = HomeProfileChartAxis.yearTicks(labels, width: plot.width, spacing: 26)
                        for tick in years {
                            let label = Text(String(tick.year)).font(.system(size: 9)).foregroundColor(.secondary)
                            context.draw(label, at: CGPoint(x: plot.minX + tick.fraction * plot.width, y: plot.maxY + 12))
                        }
                    } else {
                        let axisLabels = samples.map {
                            context.resolve(Text(verbatim: $0.label).font(.system(size: 12))
                                .foregroundColor(.secondary))
                        }
                        var labelEdge = -CGFloat.infinity
                        let finalLabelStart = plot.maxX - (axisLabels.last?.measure(in: size).width ?? 0) / 2
                        for (index, label) in axisLabels.enumerated() {
                            let x = abscissa(index)
                            let halfLabel = label.measure(in: size).width / 2
                            let isLast = index == samples.count - 1
                            if isLast || (x - halfLabel >= labelEdge + 4 && x + halfLabel + 4 <= finalLabelStart) {
                                context.draw(label, at: CGPoint(x: x, y: plot.maxY + 12))
                                labelEdge = x + halfLabel
                            }
                        }
                    }
                    for curve in frame.curves {
                        var previous: (CGPoint, Vertex)?
                        var dashPhase: CGFloat = 0
                        for vertex in curve.points {
                            guard let vertex else { previous = nil; dashPhase = 0; continue }
                            let point = CGPoint(x: plot.minX + vertex.x * plot.width, y: y(vertex.value))
                            if let (start, prior) = previous {
                                let line = Path { path in
                                    path.move(to: start)
                                    path.addLine(to: point)
                                }
                                let hues = Gradient(colors: [prior.style.colour, vertex.style.colour])
                                var segment = context
                                segment.opacity = min(prior.lineOpacity, vertex.lineOpacity)
                                segment.stroke(line, with: .linearGradient(hues, startPoint: start, endPoint: point),
                                               style: StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: vertex.style.dash,
                                                                  dashPhase: dashPhase))
                                dashPhase += hypot(point.x - start.x, point.y - start.y)
                            }
                            context.fill(Path(ellipseIn: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)),
                                         with: .color(vertex.style.colour.opacity(vertex.opacity)))
                            previous = (point, vertex)
                        }
                    }
                }
            }
            .frame(minHeight: 92, maxHeight: .infinity)
            .accessibilityLabel("Graphique, \(destination.count) valeurs")
        }
    }
}

private struct HomeDriverDashboardAnchor: Codable, Equatable, Sendable {
    let column: Int
    let y: CGFloat
}

private struct HomeDriverDashboardSlot: LayoutValueKey {
    struct Value: Sendable {
        var span = 2
        var anchor: HomeDriverDashboardAnchor?
        var priority = false
        var closesGapBelow = false
    }
    static let defaultValue = Value()
}

private struct HomeDriverDashboardLayout: Layout {
    let gap: CGFloat

    struct Cell {
        let index: Int
        let frame: CGRect
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        let cells = cells(in: width, subviews: subviews)
        return CGSize(width: width, height: cells.map(\.frame.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for cell in cells(in: bounds.width, subviews: subviews) {
            subviews[cell.index].place(at: CGPoint(x: bounds.minX + cell.frame.minX, y: bounds.minY + cell.frame.minY),
                                       anchor: .topLeading, proposal: ProposedViewSize(cell.frame.size))
        }
    }

    private func cells(in width: CGFloat, subviews: Subviews) -> [Cell] {
        let pitch = (width + gap) / 6
        var placed: [Cell] = []
        let preferred = subviews.indices.first { subviews[$0][HomeDriverDashboardSlot.self].priority }
        let order = preferred.map { index in [index] + subviews.indices.filter { $0 != index } }
            ?? Array(subviews.indices)
        for index in order {
            let slot = subviews[index][HomeDriverDashboardSlot.self]
            let lastColumn = 6 - slot.span
            let cellWidth = max(0, pitch * CGFloat(slot.span) - gap)
            let height = subviews[index].sizeThatFits(ProposedViewSize(width: cellWidth, height: nil)).height
            let top = slot.anchor?.y ?? 0
            let column = min(lastColumn, slot.anchor?.column ?? 0)
            let levels = Set([top] + placed.map { $0.frame.maxY + gap }.filter { $0 >= top }).sorted()
            var position: CGRect?
            for y in levels {
                let left = y == top ? column : 0
                position = (left...lastColumn).lazy.map { column in
                    CGRect(x: CGFloat(column) * pitch, y: y, width: cellWidth, height: height)
                }.first { frame in
                    !placed.contains { overlaps($0.frame, frame) }
                }
                if position != nil { break }
            }
            if let position { placed.append(Cell(index: index, frame: position)) }
        }
        // Read-mode charts are shorter than their editor cards. Remove that leftover empty band.
        let removableGaps = placed.compactMap { cell -> (edge: CGFloat, height: CGFloat)? in
            guard subviews[cell.index][HomeDriverDashboardSlot.self].closesGapBelow,
                  let nextY = placed.lazy.map(\.frame.minY).filter({ $0 >= cell.frame.maxY - 0.01 }).min() else { return nil }
            let extra = nextY - cell.frame.maxY - gap
            return extra > 0.01 ? (nextY, extra) : nil
        }
        // Match the heights of adjacent cards whenever the next card below leaves room.
        return placed.map { cell in
            let sameRow = placed.filter { abs($0.frame.minY - cell.frame.minY) < 0.01 }
            let rowBottom = sameRow.map(\.frame.maxY).max() ?? cell.frame.maxY
            let nextTop = placed.lazy.filter {
                $0.frame.minY > cell.frame.minY + 0.01
                    && $0.frame.minX < cell.frame.maxX && $0.frame.maxX > cell.frame.minX
            }.map { $0.frame.minY - gap }.min() ?? rowBottom
            var frame = cell.frame
            frame.size.height = max(frame.height, min(rowBottom, nextTop) - frame.minY)
            let removed = removableGaps.reduce(CGFloat.zero) { total, band in
                total + (frame.minY >= band.edge ? band.height : 0)
            }
            frame.origin.y -= removed
            return Cell(index: cell.index, frame: frame)
        }
    }

    private func overlaps(_ first: CGRect, _ second: CGRect) -> Bool {
        let inset = 0.01 - gap / 2
        return first.insetBy(dx: inset, dy: inset).intersects(second.insetBy(dx: inset, dy: inset))
    }
}

private struct HomeDashboardEnterEditing: ViewModifier {
    let enabled: Bool
    let enter: () -> Void

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 1, maximumDistance: 16).onEnded { completed in
                    if completed && enabled { enter() }
                },
                including: enabled ? .all : .none
            )
    }
}

private struct HomeDashboardAutofitButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .frame(width: 36, height: 36)
                .modifier(HomeGlass(radius: 18, clear: true))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Autofit")
        .accessibilityHint("Agrandit les bulles pour utiliser la place libre")
    }
}

private struct HomeDashboardInteraction {
        let widget: HomeDriverWidget
        let frame: CGRect
        let resizing: Bool
        let growsLeft: Bool
        let initialDraft: [HomeDriverWidget]
        let anchors: [String: HomeDriverDashboardAnchor]
        let levels: [CGFloat]
        var destination: HomeDriverDashboardAnchor?
        var translation: CGSize = .zero
    }

private enum HomeDashboardPlacement {
    static func height(_ halfRows: Int) -> CGFloat {
        CGFloat(halfRows) * 45 - 8
    }

    static func resizeOffset(for frame: CGRect, grid: CGRect) -> CGFloat {
        min(25, grid.maxX + 6 - frame.maxX)
    }

    static func autofit(_ cards: [HomeDriverWidget], frames: [String: CGRect],
                        grid: CGRect, gap: CGFloat) -> [HomeDriverWidget] {
        guard grid.width > 0 else { return cards }
        let pitch = (grid.width + gap) / 6
        var occupied = cards.compactMap { card in frames[card.key].map { (key: card.key, frame: $0) } }
        occupied.sort {
            if $0.frame.minY != $1.frame.minY { return $0.frame.minY < $1.frame.minY }
            return $0.frame.minX < $1.frame.minX
        }
        var dimensions: [String: (span: Int, height: Int)] = [:]
        let cardsByKey = Dictionary(uniqueKeysWithValues: cards.map { ($0.key, $0) })
        let inset = 0.01 - gap / 2
        for index in occupied.indices {
            let cell = occupied[index]
            guard let card = cardsByKey[cell.key] else { continue }
            let column = Int(((cell.frame.minX - grid.minX) / pitch).rounded())
            let span = card.span
            let bottom = occupied.indices.lazy.filter { $0 != index }.map { occupied[$0].frame.maxY }.max()
                ?? cell.frame.maxY
            var best = cell.frame
            for wider in [6, 4, 3, 2] where wider >= span {
                let left = max(0, column + span - wider)
                let right = min(column, 6 - wider)
                guard left <= right else { continue }
                for rows in (card.heightUnits...8).reversed() where wider > span || rows > card.heightUnits {
                    let newHeight = max(cell.frame.height, height(rows))
                    if newHeight > cell.frame.height && cell.frame.minY + newHeight > bottom + 0.01 { continue }
                    let newWidth = CGFloat(wider) * pitch - gap
                    guard newWidth * newHeight > best.width * best.height + 0.01 else { continue }
                    let candidates = (left...right).reversed().map {
                        CGRect(x: grid.minX + CGFloat($0) * pitch, y: cell.frame.minY,
                               width: newWidth, height: newHeight)
                    }
                    guard let fit = candidates.first(where: { frame in
                        !occupied.indices.contains { other in
                            other != index && occupied[other].frame.insetBy(dx: inset, dy: inset)
                                .intersects(frame.insetBy(dx: inset, dy: inset))
                        }
                    }) else { continue }
                    best = fit
                    dimensions[cell.key] = (wider, rows)
                }
            }
            occupied[index].frame = best
        }
        guard !dimensions.isEmpty else { return cards }
        let positions = Dictionary(uniqueKeysWithValues: occupied.map { ($0.key, $0.frame) })
        return cards.map { original in
            guard let frame = positions[original.key] else { return original }
            var card = original
            if let dimensions = dimensions[card.key] {
                card.width = dimensions.span
                card.halfRows = dimensions.height
            }
            let column = Int(((frame.minX - grid.minX) / pitch).rounded())
            card.anchor = .init(column: max(0, min(6 - card.span, column)), y: max(0, frame.minY - grid.minY))
            return card
        }
    }

    private static func nearestHandle(at point: CGPoint, cards: [HomeDriverWidget],
                                      frames: [String: CGRect], grid: CGRect) -> (key: String, resize: Bool)? {
        var nearest: (key: String, resize: Bool, distance: CGFloat)?
        for widget in cards {
            guard let frame = frames[widget.key] else { continue }
            for resize in [false, true] {
                let target = CGRect(x: resize ? frame.maxX - 44 + resizeOffset(for: frame, grid: grid) : frame.minX - 12,
                                    y: resize ? frame.maxY - 32 : frame.minY - 25, width: 44, height: 44)
                guard target.contains(point) else { continue }
                let distance = hypot(point.x - target.midX, point.y - target.midY)
                if distance < (nearest?.distance ?? .infinity) { nearest = (widget.key, resize, distance) }
            }
        }
        return nearest.map { ($0.key, $0.resize) }
    }

    static func classify(_ point: CGPoint, editing: Bool, cards: [HomeDriverWidget],
                         frames: [String: CGRect], grid: CGRect) -> Bool? {
        if editing, let handle = nearestHandle(at: point, cards: cards, frames: frames, grid: grid) {
            return handle.resize ? true : nil
        }
        return cards.contains { frames[$0.key]?.contains(point) == true } ? false : nil
    }

    static func begin(at point: CGPoint, resizing: Bool, cards: [HomeDriverWidget],
                      frames: [String: CGRect], grid: CGRect, gap: CGFloat) -> HomeDashboardInteraction? {
        let key = resizing ? nearestHandle(at: point, cards: cards, frames: frames, grid: grid)?.key
            : cards.first(where: { frames[$0.key]?.contains(point) == true })?.key
        guard let key, let widget = cards.first(where: { $0.key == key }), let frame = frames[key] else { return nil }
        let pitch = (grid.width + gap) / 6
        guard grid.width > 0, pitch > 0 else { return nil }
        var anchors: [String: HomeDriverDashboardAnchor] = [:]
        var levels: Set<CGFloat> = [0]
        for card in cards {
            guard let tile = frames[card.key] else { continue }
            let y = max(0, tile.minY - grid.minY)
            let column = min(6 - card.span, max(0, Int(((tile.minX - grid.minX) / pitch).rounded())))
            anchors[card.key] = .init(column: column, y: y)
            levels.insert(y)
            levels.insert(y + tile.height + gap)
        }
        let growsLeft = resizing && widget.span < 6 && anchors[key]?.column == 6 - widget.span
        return HomeDashboardInteraction(widget: widget, frame: frame, resizing: resizing, growsLeft: growsLeft,
                                        initialDraft: cards, anchors: anchors, levels: levels.sorted(),
                                        destination: anchors[key])
    }

    static func commit(_ cards: [HomeDriverWidget], preferred key: String) -> [HomeDriverWidget] {
        guard let index = cards.firstIndex(where: { $0.key == key }) else { return cards }
        var result = cards
        let card = result.remove(at: index)
        result.insert(card, at: 0)
        return result
    }

    static func adjust(_ widget: HomeDriverWidget, by delta: Int) -> HomeDriverWidget {
        let widths = [2, 3, 4, 6].filter { $0 >= HomeDriverWidget.minimumWidth(widget.id) }
        let current = widths.firstIndex(of: widget.span) ?? 0
        var revised = widget
        revised.width = widths[min(widths.count - 1, max(0, current + delta))]
        revised.halfRows = min(8, max(HomeDriverWidget.minimumHeight(widget.id) * 2, widget.heightUnits + delta))
        return revised
    }

    static func shift(_ cards: [HomeDriverWidget], key: String, by delta: Int) -> [HomeDriverWidget] {
        guard let index = cards.firstIndex(where: { $0.key == key }),
              cards.indices.contains(index + delta) else { return cards }
        let target = index + delta
        var result = cards
        result[index].anchor = cards[target].anchor
        result[target].anchor = cards[index].anchor
        result.swapAt(index, target)
        return result
    }
}

private extension HomeDashboardInteraction {
    var resizeWidth: CGFloat { frame.width + translation.width * (growsLeft ? -1 : 1) }

    func moved(in grid: CGRect, gap: CGFloat) -> Self? {
        let pitch = (grid.width + gap) / 6
        guard pitch > 0 else { return nil }
        let x = frame.minX + translation.width - grid.minX
        let centerY = frame.midY + translation.height - grid.minY
        let column = min(6 - widget.span, max(0, Int((x / pitch).rounded())))
        guard let y = levels.min(by: {
            abs($0 + frame.height / 2 - centerY) < abs($1 + frame.height / 2 - centerY)
        }) else { return nil }
        let target = HomeDriverDashboardAnchor(column: column, y: y)
        guard target != destination else { return nil }
        var updated = self
        updated.destination = target
        return updated
    }

    func placement(for widget: HomeDriverWidget) -> [HomeDriverWidget] {
        initialDraft.map { original in
            var card = original.key == widget.key ? widget : original
            if card.key == widget.key, let destination {
                let column = growsLeft ? 6 - widget.span : min(destination.column, 6 - widget.span)
                card.anchor = .init(column: column, y: destination.y)
            } else {
                card.anchor = anchors[card.key] ?? original.anchor
            }
            return card
        }
    }

    func resized(in gridWidth: CGFloat, gap: CGFloat) -> HomeDriverWidget? {
        guard gridWidth > 0 else { return nil }
        let minimumWidth = HomeDriverWidget.minimumWidth(widget.id)
        let span = [2, 3, 4, 6].last { span in
            let target = (gridWidth + gap) * CGFloat(span) / 6 - gap
            return span >= minimumWidth && target * (span == 6 ? 0.95 : 1) <= resizeWidth
        } ?? minimumWidth
        let measuredHeight = max(0, frame.height - HomeDashboardPlacement.height(widget.heightUnits))
        let minimumRows = HomeDriverWidget.minimumHeight(widget.id) * 2
        let rows = (minimumRows...8).last {
            HomeDashboardPlacement.height($0) + measuredHeight <= frame.height + translation.height
        } ?? minimumRows
        var revision = widget
        revision.width = span
        revision.halfRows = rows
        return revision
    }
}

private enum HomeDashboardConfirmationAction: Equatable { case cancel, save }

private struct HomeDashboardConfirmation: View {
    let action: HomeDashboardConfirmationAction
    let singleTitle: String
    let targetName: String
    let save: (Bool) -> Void
    let quit: () -> Void
    let resume: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presented = false
    @State private var pressed = false
    @State private var closing = false

    private var scale: CGFloat {
        if reduceMotion || closing { return 1 }
        if pressed { return 1.035 }
        return presented ? 1 : 1.055
    }

    var body: some View {
        let savesLayout = action == .save
        return ZStack {
            Color.black.opacity(presented ? 0.38 : 0).ignoresSafeArea()
                .onTapGesture { dismiss(then: resume) }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 22) {
                Text(savesLayout
                     ? "Enregistrer cette disposition pour tous ou seulement pour \(targetName) ? « Pour tous » remplace aussi les dispositions personnalisées."
                     : "Quitter la modification de la grille ? Les changements seront perdus.")
                    .font(.body)
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .accessibilityAddTraits(.isHeader)

                VStack(spacing: 8) {
                    if savesLayout {
                        Button { dismiss { save(true) } } label: {
                            confirmationLabel("Pour tous", colour: .blue)
                        }
                        Button { dismiss { save(false) } } label: {
                            confirmationLabel(singleTitle, colour: .blue)
                        }
                    } else {
                        Button { dismiss(then: quit) } label: {
                            confirmationLabel("Quitter", colour: .blue)
                        }
                    }

                    Button {
                        dismiss(then: resume)
                    } label: {
                        confirmationLabel("Continuer", colour: .white)
                    }
                    .accessibilityLabel("Continuer la modification")
                }
                .buttonStyle(HomeDashboardConfirmationPress(pressChanged: updatePress))
            }
            .padding(16)
            .frame(maxWidth: 360)
            .modifier(HomeGlass(radius: 34))
            .scaleEffect(scale)
            .opacity(presented ? 1 : 0)
            .padding(.horizontal, 20)
            .accessibilityElement(children: .contain)
        }
        .allowsHitTesting(presented && !closing)
        .task {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
            guard !Task.isCancelled, !closing else { return }
            withAnimation(.easeOut(duration: reduceMotion ? 0.14 : 0.24)) { presented = true }
        }
    }

    private func updatePress(_ pressing: Bool) {
        guard !closing, pressed != pressing else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: pressing ? 0.10 : 0.16)) {
            pressed = pressing
        }
    }

    private func dismiss(then complete: @escaping () -> Void) {
        guard !closing else { return }
        withAnimation(.easeOut(duration: reduceMotion ? 0.14 : 0.21), completionCriteria: .logicallyComplete) {
            closing = true
            pressed = false
            presented = false
        } completion: {
            complete()
        }
    }

    private func confirmationLabel(_ title: String, colour: Color) -> some View {
        Text(title)
            .font(.body.weight(.semibold))
            .foregroundStyle(colour)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(.white.opacity(0.12), in: Capsule())
            .contentShape(Capsule())
    }
}

private struct HomeDashboardConfirmationPress: ButtonStyle {
    let pressChanged: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.88 : 1)
            .onChange(of: configuration.isPressed) { _, pressed in pressChanged(pressed) }
    }
}

private struct HomeDashboardEditHandle: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .modifier(HomeGlass(radius: 12, clear: true))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

private struct HomeDashboardDragPreview<Content: View>: View {
    let active: HomeDashboardInteraction
    let frame: CGRect?
    let origin: CGPoint
    @ViewBuilder let content: () -> Content

    var body: some View {
        Group {
            if active.resizing {
                let tile = frame ?? active.frame
                let width = max(tile.width, active.resizeWidth)
                let x = active.growsLeft ? tile.maxX - width : tile.minX
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .frame(width: width + 5, height: max(tile.height, active.frame.height + active.translation.height) + 5)
                    .offset(x: x - origin.x - (active.growsLeft ? 5 : 0), y: tile.minY - origin.y)
            } else {
                content()
                    .frame(width: active.frame.width, height: active.frame.height, alignment: .topLeading)
                    .shadow(color: .black.opacity(0.5), radius: 12, y: 5)
                    .offset(x: active.frame.minX - origin.x + active.translation.width,
                            y: active.frame.minY - origin.y + active.translation.height)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct HomeDashboardTouchBridge: UIViewRepresentable {
    let holdDuration: Double
    let classify: (CGPoint) -> Bool?
    let begin: (CGPoint, Bool) -> Void
    let move: (CGPoint, CGSize) -> Void
    let end: (CGPoint, Bool) -> Void

    func makeUIView(context: Context) -> Host { Host() }

    func updateUIView(_ uiView: Host, context: Context) {
        uiView.recognizer.holdDuration = holdDuration
        uiView.recognizer.classify = classify
        uiView.recognizer.begin = begin
        uiView.recognizer.move = move
        uiView.recognizer.end = end
        uiView.attach()
    }

    static func dismantleUIView(_ uiView: Host, coordinator: ()) {
        uiView.detach()
    }

    final class Host: UIView {
        let recognizer = HomeDashboardTouchGesture(target: nil, action: nil)

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attach()
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            attach()
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        func attach() {
            guard window != nil else { detach(); return }
            var parent = superview
            while let view = parent {
                if let scrollView = view as? UIScrollView {
                    guard recognizer.view !== scrollView else { return }
                    detach()
                    scrollView.addGestureRecognizer(recognizer)
                    scrollView.panGestureRecognizer.require(toFail: recognizer)
                    return
                }
                parent = view.superview
            }
        }

        func detach() { recognizer.view?.removeGestureRecognizer(recognizer) }
    }
}

private final class HomeDashboardTouchGesture: UIGestureRecognizer {
    var holdDuration = 0.5
    var classify: ((CGPoint) -> Bool?)?
    var begin: ((CGPoint, Bool) -> Void)?
    var move: ((CGPoint, CGSize) -> Void)?
    var end: ((CGPoint, Bool) -> Void)?
    private var primary: UITouch?
    private var secondary: UITouch?
    private var origin = CGPoint.zero
    private var lastSecondaryY: CGFloat = 0
    private var resizing = false
    private var hold: Task<Void, Never>?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if primary != nil {
            if isEditing, secondary == nil, let touch = touches.first {
                secondary = touch
                lastSecondaryY = location(touch).y
            } else if !isEditing {
                state = .failed
            }
            return
        }
        guard touches.count == 1, let touch = touches.first else { state = .failed; return }
        origin = location(touch)
        guard let resizing = classify?(origin) else { state = .failed; return }
        primary = touch
        self.resizing = resizing
        if !resizing {
            let duration = holdDuration
            hold = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(duration)) } catch { return }
                guard let self, primary != nil, state == .possible else { return }
                start()
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let primary, touches.contains(primary) {
            let point = location(primary)
            let translation = CGSize(width: point.x - origin.x, height: point.y - origin.y)
            let tolerance: CGFloat = resizing ? 8 : 16
            if state == .possible, hypot(translation.width, translation.height) > tolerance {
                if resizing { start() } else { state = .failed }
            }
            if isEditing {
                state = .changed
                move?(point, translation)
            }
        }
        if isEditing, let secondary, touches.contains(secondary), let scroll = view as? UIScrollView {
            let y = location(secondary).y
            let inset = scroll.adjustedContentInset
            let minY = -inset.top
            let maxY = max(minY, scroll.contentSize.height - scroll.bounds.height + inset.bottom)
            let offset = min(maxY, max(minY, scroll.contentOffset.y + lastSecondaryY - y))
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: offset), animated: false)
            lastSecondaryY = y
            if let primary {
                let point = location(primary)
                move?(point, CGSize(width: point.x - origin.x, height: point.y - origin.y))
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches, cancelled: true)
    }

    override func reset() {
        hold?.cancel()
        hold = nil
        primary = nil
        secondary = nil
    }

    private var isEditing: Bool { state == .began || state == .changed }

    private func start() {
        state = .began
        begin?(origin, resizing)
    }

    private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
        if let secondary, touches.contains(secondary) { self.secondary = nil }
        guard let primary, touches.contains(primary) else { return }
        if isEditing {
            end?(location(primary), cancelled)
            state = cancelled ? .cancelled : .ended
        } else {
            state = .failed
        }
    }

    private func location(_ touch: UITouch) -> CGPoint {
        touch.location(in: view?.window)
    }
}

private struct HomeDriverProfile: View {
    typealias Driver = HomeDriverArchive.Driver

    let driver: Driver
    let archive: HomeDriverArchive
    let serverURL: URL
    let media: HomeDriverMedia
    let close: () -> Void
    let openDriver: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.appBottomMenuTrailingSpace) private var dashboardMenuClearance
    @State private var careerYear: Int?
    @State private var entries: [HomeDriverArchive.Participation]?
    @State private var entryLoadFailed = false
    @State private var sportingHistory: HomeDriverSportingHistory?
    @State private var shownMetric: HomeDriverMetric?
    @State private var openedEvent: HomeDriverPointsChart.Point?
    @State private var profileSize: CGSize = .zero
    @State private var compactProfile = false
    @AppStorage("formulive.driver.dashboard.v2") private var savedDashboard = ""
    @AppStorage("formulive.driver.dashboard.perDriver") private var savedDriverDashboards = Data()
    @State private var draft: [HomeDriverWidget]?
    @State private var showsCatalogue = false
    @State private var catalogueSource = "all"
    @State private var confirmation: HomeDashboardConfirmationAction?
    @State private var telemetry: [Int: [HomeSessionArchive.ProfileTelemetry]] = [:]
    @State private var interaction: HomeDashboardInteraction?
    @State private var dashboardScrollProgress = 0.0
    @State private var loadedSeasonColours: [Int: Color] = [:]
    @State private var loadedCareerTeams: [String] = []
    @State private var glowTransition: (from: Color, began: Date)?
    @State private var tileFrames: [String: CGRect] = [:]
    @State private var catalogueQuery = ""
    @State private var gridFrame = CGRect.zero
    @AppStorage("formulive.driver.dashboard.opponents") private var savedOpponents = Data()
    @AppStorage("formulive.driver.dashboard.versusPeriods") private var savedVersusPeriods = Data()
    @AppStorage("formulive.driver.dashboard.versusFlags") private var savedVersusFlags = Data()
    @State private var draftOpponents: [String]?
    @State private var showsVersusPicker = false
    @State private var versusSettingsKey: String?
    @State private var versusQuery = ""
    @State private var showsFormerOpponents = false
    @State private var opponentEntries: [String: [HomeDriverArchive.Participation]] = [:]
    @State private var cumulativePointCharts: Set<String> = []
    @State private var opponentHistories: [String: HomeDriverSportingHistory] = [:]
    @State private var versusTelemetry: [Int: [String: [HomeSessionArchive.ProfileTelemetry]]] = [:]

    private var dashboardAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86)
    }

    private let tileGap: CGFloat = 12

    private static let profileSpace = "driver-profile"

    init(driver: Driver, archive: HomeDriverArchive, serverURL: URL, media: HomeDriverMedia,
         initialYear: Int?, close: @escaping () -> Void, openDriver: @escaping (String) -> Void) {
        self.driver = driver
        self.archive = archive
        self.serverURL = serverURL
        self.media = media
        self.close = close
        self.openDriver = openDriver
        let years = driver.seasons.filter { $0.totalRaceStarts > 0 }.map(\.year)
        let requested = initialYear.flatMap { years.contains($0) ? $0 : nil }
        _careerYear = State(initialValue: requested ?? (years.count == 1 ? years.first : nil))
    }

    private var resultsFade: HomeDriverProfileScrollFade {
        HomeDriverProfileScrollFade(displayScale: displayScale)
    }

    private var careerSeasons: [HomeDriverArchive.Season] {
        driver.seasons.filter { $0.totalRaceStarts > 0 }
    }

    private var selectedSeason: HomeDriverArchive.Season? {
        careerSeasons.first { $0.year == careerYear }
    }

    private var careerTeams: [String] {
        var seen = Set<String>()
        return (loadedCareerTeams + careerSeasons.sorted { $0.year < $1.year }.flatMap(\.constructors))
            .filter { seen.insert($0).inserted }
    }

    var body: some View {
        let request = comparisonRequest
        return VStack(spacing: 8) {
            HStack {
                Button {
                    HomeHaptics.navigation()
                    if draft != nil { requestEditConfirmation(.cancel) } else { close() }
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 44, height: 44)
                        .modifier(HomeGlass(radius: 22))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Retour aux pilotes")
                Text("Pilotes").font(.headline).lineLimit(1).minimumScaleFactor(0.68)
                Spacer(minLength: 0)
                HStack(spacing: 4) { dashboardControls }.buttonStyle(.plain)
            }
            let season = selectedSeason
            HomeDriverCard(driver: driver, archive: archive, media: media,
                           subtitle: driver.nationality,
                           teams: season?.constructors ?? careerTeams, badge: nil, emphasis: compactProfile ? 0 : 1)
            if !profileOpponentIDs.isEmpty { versusLegend }
            HomeDriverCareerTimeline(seasons: careerSeasons, grandsPrix: archive.grandsPrixPerYear,
                                     media: media, selection: $careerYear)
                .zIndex(1)
            careerSummary(season)
                .padding(.top, -resultsFade.height - 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .coordinateSpace(name: Self.profileSpace)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { profileSize = $0 }
        .background(.black)
        .accessibilityHidden(shownMetric != nil || openedEvent != nil || showsCatalogue || showsVersusPicker || confirmation != nil || versusSettingsKey != nil)
        .overlay {
            if confirmation == nil, showsCatalogue {
                HomeDriverMetricSheet(close: { showsCatalogue = false }) { drag, scrollDrag, atTop, dismiss in
                    dashboardCatalogue(drag: drag, scrollDrag: scrollDrag, atTop: atTop, dismiss: dismiss)
                }
            } else if showsVersusPicker {
                HomeDriverMetricSheet(close: { showsVersusPicker = false }) { drag, scrollDrag, atTop, dismiss in
                    versusPicker(drag: drag, scrollDrag: scrollDrag, atTop: atTop, dismiss: dismiss)
                }
                .transition(.identity)
            } else if let metric = shownMetric {
                HomeDriverMetricSheet(close: { shownMetric = nil }) { drag, scrollDrag, atTop, _ in
                    HomeDriverMetricDetail(metric: metric, driver: driver, archive: archive,
                                           season: selectedSeason,
                                           circuit: sportingHistory?.summary(year: careerYear).bestCircuit,
                                           duels: sportingHistory?.summary(year: nil).duels ?? [],
                                           panelDrag: drag, scrollDrag: scrollDrag, atTop: atTop,
                                           openDriver: showDriver)
                }
                .transition(.identity)
            } else if let point = openedEvent, let event = point.event {
                HomeDriverGrandPrixDetail(event: event, point: point, archive: archive, serverURL: serverURL,
                                          close: { openedEvent = nil })
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: openedEvent?.id)
        .overlay {
            ZStack {
                if let confirmation {
                    dashboardConfirmation(confirmation)
                        .transition(.identity)
                        .zIndex(1)
                } else if let key = versusSettingsKey, let widget = draft?.first(where: { $0.key == key }) {
                    HomeDriverMetricSheet(close: { versusSettingsKey = nil }) { drag, _, _, _ in
                        versusCardSettings(widget, panelDrag: drag)
                    }
                    .transition(.identity)
                        .zIndex(1)
                }
            }
            .allowsHitTesting(confirmation != nil || versusSettingsKey != nil)
        }
        .onChange(of: statGlow) { previous, _ in
            guard !reduceMotion else { glowTransition = nil; return }
            guard selectedSeason != nil else { return }
            let now = Date.now
            glowTransition = (animatedGlow(destination: previous, at: now), now)
        }
        .onChange(of: careerYear) { previous, next in
            guard !reduceMotion, next == nil, let previous else { return }
            let now = Date.now
            let colour = seasonColours[previous] ?? .gray
            glowTransition = (animatedGlow(destination: colour, at: now), now)
        }
        .task(id: request.participations) {
            for id in request.participations {
                guard !Task.isCancelled, opponentEntries[id] == nil,
                      let candidate = archive.drivers.first(where: { $0.id == id }) else { continue }
                let results = try? await HomeDriverArchive.participations(for: candidate)
                if !Task.isCancelled { opponentEntries[id] = results ?? [] }
            }
        }
        .task(id: request.history) {
            for id in request.history {
                guard !Task.isCancelled, opponentHistories[id] == nil,
                      let opponent = archive.drivers.first(where: { $0.id == id }) else { continue }
                let history = await HomeDriverSportingHistory.resultsOnly(driver: opponent, archive: archive)
                if !Task.isCancelled { opponentHistories[id] = history }
            }
        }
        .task(id: request.telemetry) {
            for target in request.telemetry {
                guard !Task.isCancelled, versusTelemetry[target.year]?[target.id] == nil,
                      let candidate = archive.drivers.first(where: { $0.id == target.id }) else { continue }
                if target.id == driver.id, let cached = telemetry[target.year] {
                    versusTelemetry[target.year, default: [:]][target.id] = cached
                    continue
                }
                let result = await HomeSessionArchive.profileTelemetry(year: target.year, driver: candidate,
                                                                       events: archive.events, serverURL: serverURL)
                if !Task.isCancelled { versusTelemetry[target.year, default: [:]][target.id] = result }
            }
        }
        .task(id: glowTransition?.began) {
            guard let began = glowTransition?.began else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            if !Task.isCancelled, glowTransition?.began == began { glowTransition = nil }
        }
        .task {
            guard entries == nil, !entryLoadFailed else { return }
            do {
                let participation = try await HomeDriverArchive.participations(for: driver)
                try Task.checkCancellation()
                entries = participation
            } catch {
                if !Task.isCancelled { entryLoadFailed = true }
            }
        }
        .task(id: entries != nil) {
            guard let entries else { return }
            loadedSeasonColours = makeSeasonColours(entries: entries)
            let dateByEvent = Dictionary(uniqueKeysWithValues: archive.events.map { ($0.id, $0.date) })
            loadedCareerTeams = entries.sorted {
                (dateByEvent[$0.raceId] ?? "", $0.raceId) < (dateByEvent[$1.raceId] ?? "", $1.raceId)
            }.flatMap { entry in
                (entry.sessions[.race] ?? []).compactMap { result in
                    guard let team = result.constructorId,
                          !["DNS", "DNQ", "DNPQ", "DNA", "WD"].contains(result.positionText ?? "")
                          || (result.laps ?? 0) > 0 else { return nil }
                    return team
                }
            }
            guard sportingHistory == nil else { return }
            let history = await HomeDriverSportingHistory.build(driver: driver, archive: archive, entries: entries)
            if !Task.isCancelled { sportingHistory = history }
        }
    }

    private func pointsForChart(_ season: HomeDriverArchive.Season?) -> [HomeDriverPointsChart.Point] {
        guard let season else { return seasonPoints }
        guard let entries else { return [] }
        return racePoints(season, entries: entries)
    }

    private var seasonPoints: [HomeDriverPointsChart.Point] {
        let colours = seasonColours
        return careerSeasons.sorted { $0.year < $1.year }.map { season in
            .init(id: season.year, label: String(season.year), points: season.totalPoints,
                  colour: colours[season.year] ?? .gray, position: season.positionText, event: nil, entry: nil)
        }
    }

    private var seasonColours: [Int: Color] {
        if !loadedSeasonColours.isEmpty { return loadedSeasonColours }
        return makeSeasonColours(entries: [])
    }

    private func makeSeasonColours(entries: [HomeDriverArchive.Participation]) -> [Int: Color] {
        let yearByEvent = Dictionary(uniqueKeysWithValues: archive.events.map { ($0.id, $0.year) })
        var startsByTeam: [Int: [String: Int]] = [:]
        for entry in entries {
            guard let year = yearByEvent[entry.raceId] else { continue }
            let teams = Set((entry.sessions[.race] ?? []).compactMap(\.constructorId))
            for team in teams { startsByTeam[year, default: [:]][team, default: 0] += 1 }
        }
        return Dictionary(uniqueKeysWithValues: careerSeasons.map { season in
            let counts = startsByTeam[season.year] ?? [:]
            let team = season.constructors.max { counts[$0, default: 0] < counts[$1, default: 0] }
            return (season.year, pointsColour(team))
        })
    }

    private func racePoints(_ season: HomeDriverArchive.Season, entries: [HomeDriverArchive.Participation])
        -> [HomeDriverPointsChart.Point] {
        let byEvent = Dictionary(uniqueKeysWithValues: entries.map { ($0.raceId, $0) })
        return archive.events.filter { $0.year == season.year }.sorted { $0.round < $1.round }.map { event in
            let entry = byEvent[event.id]
            let race = entry?.sessions[.race] ?? []
            let sprint = entry?.sessions[.sprint] ?? []
            let result = race.first ?? sprint.first
            let team = result?.constructorId ?? (season.constructors.count == 1 ? season.constructors.first : nil)
            let points = (race + sprint).reduce(0) { $0 + ($1.points ?? 0) }
            return .init(id: event.id, label: event.flag ?? "🏁", points: points,
                         colour: pointsColour(team), position: result?.positionText ?? result?.positionNumber.map { String($0) },
                         event: event, entry: entry)
        }
    }

    private func pointsColour(_ team: String?) -> Color {
        guard let team else { return .gray }
        return homeConstructorColour(team, media: media)
    }

    private var driverDashboards: [String: [HomeDriverWidget]] {
        (try? JSONDecoder().decode([String: [HomeDriverWidget]].self, from: savedDriverDashboards)) ?? [:]
    }

    private var dashboard: [HomeDriverWidget] {
        if homeDashboardDebugEnabled {
            var random = HomeDashboardDebugRandom(id: driver.id)
            return random.tiles(HomeDriverWidget.catalogue, rank: debugRank).map { widget in
                var tile = widget
                tile.width = random.span(minimum: HomeDriverWidget.minimumWidth(widget.id))
                tile.height = Int.random(in: HomeDriverWidget.minimumHeight(widget.id)...4, using: &random)
                return tile
            }
        }
        let personal = driverDashboards[driver.id]
        let shared = try? JSONDecoder().decode([HomeDriverWidget].self, from: Data(savedDashboard.utf8))
        let known = Set(HomeDriverWidget.catalogue.map(\.id))
        return (personal ?? shared ?? initialDashboard).filter { known.contains($0.id) }
    }

    private func saveDashboard(forAllDrivers: Bool) {
        guard let draft else { return }
        var selections = savedOpponentSelections
        var flags = versusFlags
        var periods = versusPeriods
        let personalLayouts = driverDashboards
        let previousShared = (try? JSONDecoder().decode([HomeDriverWidget].self, from: Data(savedDashboard.utf8))) ?? []
        var legacyIDs = Set(personalLayouts.keys)
        legacyIDs.formUnion(selections.keys)
        legacyIDs.formUnion(flags.keys)
        legacyIDs.formUnion(periods.keys)
        for card in previousShared {
            if let opponents = card.opponents { legacyIDs.formUnion(opponents.keys) }
            if let enabled = card.versusEnabled { legacyIDs.formUnion(enabled.keys) }
            if let periods = card.commonYearsOnly { legacyIDs.formUnion(periods.keys) }
        }
        // Migrate old per-driver settings before replacing the shared layout or clearing private layouts.
        for id in legacyIDs where id != driver.id {
            let cards = personalLayouts[id] ?? previousShared
            if selections[id] == nil {
                var seen: Set<String> = [id]
                selections[id] = Array(cards.flatMap { $0.opponents?[id] ?? [] }.filter { seen.insert($0).inserted }.prefix(2))
            }
            for card in cards {
                if flags[id]?[card.key] == nil {
                    flags[id, default: [:]][card.key] = card.versusEnabled?[id] ?? !(card.opponents?[id] ?? []).isEmpty
                }
                if periods[id]?[card.key] == nil {
                    periods[id, default: [:]][card.key] = card.commonYearsOnly?[id]
                }
            }
            if forAllDrivers {
                let oldByMetric = Dictionary(grouping: cards, by: \.id)
                var occurrences: [String: Int] = [:]
                for target in draft {
                    let index = occurrences[target.id, default: 0]
                    occurrences[target.id] = index + 1
                    guard let matches = oldByMetric[target.id], matches.indices.contains(index) else { continue }
                    let old = matches[index]
                    if flags[id]?[target.key] == nil {
                        flags[id, default: [:]][target.key] = flags[id]?[old.key]
                    }
                    if periods[id]?[target.key] == nil {
                        periods[id, default: [:]][target.key] = periods[id]?[old.key]
                    }
                }
            }
        }
        if let draftOpponents { selections[driver.id] = draftOpponents }
        for card in draft {
            flags[driver.id, default: [:]][card.key] = versusIsEnabled(card)
            periods[driver.id, default: [:]][card.key] = usesCommonYears(card)
        }
        let layout = draft.map { card in
            var card = card
            card.opponents = nil
            card.versusEnabled = nil
            card.commonYearsOnly = nil
            return card
        }
        let encoder = JSONEncoder()
        guard let selectionData = try? encoder.encode(selections),
              let flagData = try? encoder.encode(flags),
              let periodData = try? encoder.encode(periods) else { return }
        if forAllDrivers {
            guard let data = try? encoder.encode(layout) else { return }
            savedDashboard = String(decoding: data, as: UTF8.self)
            savedDriverDashboards = Data()
        } else {
            var layouts = personalLayouts
            layouts[driver.id] = layout
            guard let data = try? encoder.encode(layouts) else { return }
            savedDriverDashboards = data
        }
        savedOpponents = selectionData
        savedVersusFlags = flagData
        savedVersusPeriods = periodData
        finishDashboardEditing()
    }

    private func finishDashboardEditing() {
        withAnimation(dashboardAnimation) {
            draft = nil
            draftOpponents = nil
            versusSettingsKey = nil
            confirmation = nil
        }
    }

    private var initialDashboard: [HomeDriverWidget] {
        let season = selectedSeason
        var usedPoints: Set<Double> = []
        let metrics: [HomeDriverMetric] = [.points, .standings, .modern]
        let sprintMetrics: Set<HomeDriverMetric> = [.sprints, .sprintWins, .driverOfDay]
        let hasSprints = (season?.totalSprintRaceStarts ?? driver.totalSprintRaceStarts) > 0
        let visiblePoints = metrics.filter { metric in
            guard let value = metric.value(driver, season: season) else { return false }
            return usedPoints.insert(value).inserted
        }
        return HomeDriverWidget.defaults.compactMap { widget in
            if let metric = widget.metric, metrics.contains(metric) {
                guard visiblePoints.contains(metric) else { return nil }
                var tile = widget
                tile.width = 6 / visiblePoints.count
                return tile
            }
            if widget.id == "races", season == nil { return nil }
            guard let metric = widget.metric else { return widget }
            if sprintMetrics.contains(metric), !hasSprints { return nil }
            return widget
        }
    }

    @ViewBuilder
    private var dashboardControls: some View {
        if draft != nil {
            Button {
                versusQuery = ""
                showsFormerOpponents = false
                showsVersusPicker = true
            } label: {
                Image(systemName: "person.2").frame(width: 36, height: 36)
                    .foregroundStyle(profileOpponentIDs.isEmpty ? Color.primary : Color.cyan)
                    .modifier(HomeGlass(radius: 18, clear: true))
            }
            .accessibilityLabel("Choisir les adversaires du profil")
            HomeDashboardAutofitButton(action: fitDriverDashboard)
            Button { requestEditConfirmation(.cancel) } label: {
                Image(systemName: "xmark").frame(width: 36, height: 36)
                    .modifier(HomeGlass(radius: 18, clear: true))
            }
            .accessibilityLabel("Annuler les modifications")
            Button { showsCatalogue = true } label: {
                Image(systemName: "plus").frame(width: 36, height: 36)
                    .modifier(HomeGlass(radius: 18, clear: true))
            }
            .accessibilityLabel("Ajouter une bulle")
            Button { requestEditConfirmation(.save) } label: {
                Image(systemName: "checkmark").frame(width: 36, height: 36)
                    .modifier(HomeGlass(radius: 18, clear: true))
            }
            .accessibilityLabel("Enregistrer la disposition")
        } else {
            Button {
                startDashboardEditing()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .frame(width: 44, height: 44)
                    .modifier(HomeGlass(radius: 22))
            }
            .accessibilityLabel("Personnaliser le profil")
        }
    }

    private func dashboardCatalogue(drag: HomePanelDrag, scrollDrag: HomePanelDrag,
                                    atTop: Binding<Bool>, dismiss: @escaping () -> Void) -> some View {
        HomeDashboardCatalogueScroll(scroll: scrollDrag, atTop: atTop) {
            HStack {
                Text("Ajouter une bulle").font(.headline)
                Spacer()
                Button(action: dismiss) {
                    Image(systemName: "xmark").frame(width: 38, height: 38)
                        .modifier(HomeGlass(radius: 19, clear: true))
                }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fermer le catalogue")
            }
            .contentShape(Rectangle())
            .gesture(drag)
        } content: { fadeHeight in
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Rechercher une bulle", text: $catalogueQuery)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 40)
                .modifier(HomeGlass(radius: 20))
                .modifier(HomeDashboardCatalogueFade(height: fadeHeight))

                Picker("Données", selection: $catalogueSource) {
                    Text("Tout").tag("all")
                    Text("Archives").tag("archive")
                    Text("LiveTiming").tag("live")
                }
                .pickerStyle(.segmented)
                .modifier(HomeDashboardCatalogueFade(height: fadeHeight))

                Button {
                    let current = draft ?? []
                    let restored = initialDashboard.map { original in
                        var tile = original
                        if let existing = current.first(where: { $0.id == original.id }) {
                            tile.opponents = existing.opponents
                            tile.versusEnabled = existing.versusEnabled
                            tile.commonYearsOnly = existing.commonYearsOnly
                        }
                        return tile
                    }
                    withAnimation(dashboardAnimation) { draft = restored }
                    dismiss()
                } label: {
                    Label("Rétablir les bulles d’origine", systemImage: "arrow.counterclockwise")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .modifier(HomeGlass(radius: 20, clear: true))
                }
                .buttonStyle(.plain)
                .modifier(HomeDashboardCatalogueFade(height: fadeHeight))

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 10)], spacing: 10) {
                    ForEach(HomeDriverWidget.catalogue.filter { widget in
                        (catalogueSource == "all" || widget.requiresLiveTiming == (catalogueSource == "live"))
                            && (catalogueQuery.isEmpty || widget.title.localizedStandardContains(catalogueQuery))
                    }) { widget in
                        Button {
                            var added = widget
                            added.instanceID = UUID().uuidString
                            withAnimation(dashboardAnimation) { draft?.append(added) }
                        } label: {
                            catalogueTile(widget)
                        }
                        .buttonStyle(.plain)
                        .modifier(HomeDashboardCatalogueFade(height: fadeHeight))
                    }
                }
            }
        }
        .padding(.horizontal, 20)
    }

    private func catalogueTile(_ widget: HomeDriverWidget) -> some View {
        let metric = widget.metric
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Image(systemName: metric?.icon ?? (widget.graph == nil ? "stopwatch" : "chart.xyaxis.line"))
                Spacer(minLength: 0)
                Image(systemName: "plus.circle")
                    .foregroundStyle(Color.blue)
            }
            .font(.caption)
            if let graph = widget.graph {
                let samples = graph == .points ? pointsForChart(selectedSeason).map {
                    HomeDriverDashboardGraph.Sample(label: $0.label, value: $0.points)
                } : graphSamples(graph, season: selectedSeason)
                HomeDriverDashboardGraph(samples: samples, colour: graphColour,
                                         byGrandPrix: graphByGrandPrix(graph, season: selectedSeason))
                    .frame(height: 92)
            } else if let metric, let value = metric.value(driver, season: selectedSeason) {
                Spacer(minLength: 0)
                Text(metric.formatted(value)).font(.headline.monospacedDigit())
            } else if metric == .circuit, let circuit = sportingHistory?.summary(year: careerYear).bestCircuit {
                Spacer(minLength: 0)
                Text(verbatim: circuit.name).font(.headline).lineLimit(1)
            } else if let metric, metric.needsResults,
                      let value = sportingHistory?.numeric(metric, year: selectedSeason?.year) {
                Spacer(minLength: 0)
                Text(metric.formatted(value)).font(.headline.monospacedDigit())
            } else {
                Spacer(minLength: 0)
                Text(widget.requiresLiveTiming ? "LiveTiming" : "—")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(verbatim: widget.title).font(.caption.weight(.semibold)).lineLimit(2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 105, alignment: .topLeading)
        .background(statGlow.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        .modifier(HomeGlass(radius: 16))
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }

    private func dashboardConfirmation(_ action: HomeDashboardConfirmationAction) -> some View {
        HomeDashboardConfirmation(action: action, singleTitle: "Seul ce pilote",
                                  targetName: driver.name,
                                  save: saveDashboard, quit: finishDashboardEditing, resume: { confirmation = nil })
    }

    private func requestEditConfirmation(_ action: HomeDashboardConfirmationAction) {
        showsCatalogue = false
        confirmation = action
    }

    private var canUseTelemetry: Bool {
        (selectedSeason?.year ?? careerSeasons.map(\.year).max() ?? 0) >= 2018
    }

    private var wantsTelemetry: Bool {
        canUseTelemetry && (draft ?? dashboard).contains { widget in
            widget.requiresLiveTiming && opponentIDs(for: widget).isEmpty
        }
    }

    private var telemetryYear: Int {
        selectedSeason?.year ?? careerSeasons.map(\.year).max() ?? 0
    }

    private func careerSummary(_ season: HomeDriverArchive.Season?) -> some View {
        let fade = resultsFade
        let summary = sportingHistory?.summary(year: season?.year)
        let widgets = draft ?? dashboard
        let editing = draft != nil
        let points = widgets.contains { $0.graph == .points } ? pointsForChart(season) : []
        let graphID = widgets.first(where: { $0.span == 6 && $0.graph != nil && ($0.graph != .points || !points.isEmpty) })?.key

        return GeometryReader { geometry in
            let blurHeight = fade.height
            let coordinateSpace = HomeDriverProfileScrollFade.space
            ScrollView {
                HomeDriverDashboardLayout(gap: tileGap) {
                    ForEach(widgets, id: \.key) { widget in
                        let floating = interaction?.widget.key == widget.key && interaction?.resizing == false
                        let span = dynamicTypeSize.isAccessibilitySize && !editing ? 6 : widget.span
                        let tracksGraph = widget.key == graphID && !floating
                        dashboardTile(widget, season: season, summary: summary, points: points)
                            .overlay {
                                if floating {
                                    RoundedRectangle(cornerRadius: 19)
                                        .strokeBorder(.gray.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                                        .allowsHitTesting(false)
                                }
                            }
                            .allowsHitTesting(!floating)
                            .contentShape(Rectangle())
                            .accessibilityHidden(floating)
                            .modifier(HomeDashboardEnterEditing(enabled: !editing, enter: startDashboardEditing))
                            .onGeometryChange(for: CGFloat?.self) { proxy in
                                guard tracksGraph else { return nil }
                                let end = proxy.frame(in: .named(coordinateSpace)).maxY
                                return min(blurHeight + 29, max(blurHeight - 9, end))
                            } action: { bottom in
                                guard let bottom, draft == nil else { return }
                                setCompactProfile(bottom < blurHeight + (compactProfile ? 28 : -8))
                            }
                            .onGeometryChange(for: CGRect?.self) {
                                !floating ? $0.frame(in: .global) : nil
                            } action: { frame in tileFrames[widget.key] = frame }
                            .transition(.opacity)
                            .layoutValue(key: HomeDriverDashboardSlot.self, value: .init(span: span,
                                anchor: dynamicTypeSize.isAccessibilitySize && !editing ? nil : widget.anchor,
                                priority: editing && interaction?.widget.key == widget.key,
                                closesGapBelow: isBareGraph(widget)))
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    let moved = abs(gridFrame.minY - frame.minY) > 0.5
                    gridFrame = frame
                    if moved, let active = interaction, !active.resizing { placeWidget(active) }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 6)
                .background(alignment: .topLeading) {
                    HomeDashboardTouchBridge(
                        holdDuration: editing ? 0.5 : 1,
                        classify: { point in
                            HomeDashboardPlacement.classify(point, editing: editing, cards: widgets,
                                                            frames: tileFrames, grid: gridFrame)
                        },
                        begin: beginDashboardGesture,
                        move: { _, translation in updateInteraction(translation: translation) },
                        end: endDashboardGesture
                    )
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                }
                if widgets.isEmpty {
                    Button("Ajouter une bulle", systemImage: "plus") {
                        if draft == nil { startDashboardEditing() }
                        showsCatalogue = true
                    }
                    .buttonStyle(.plain)
                    .padding(12)
                }
            }
            .mask(alignment: .bottom) {
                VStack(spacing: 0) {
                    Rectangle().fill(.white)
                    LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: min(fade.height, geometry.size.height / 4))
                }
            }
            .overlay(alignment: .topLeading) {
                if let interaction {
                    let origin = geometry.frame(in: .global).origin
                    interactionPreview(interaction, origin: origin, season: season, summary: summary, points: points)
                        .transition(.identity)
                }
            }
            .contentMargins(.bottom, dashboardMenuClearance, for: .scrollContent)
            .contentMargins(.top, fade.height, for: .scrollContent)
            .coordinateSpace(name: HomeDriverProfileScrollFade.space)
            .overlay(alignment: .top) { fade }
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: [Double].self) { geometry in
                let distance = geometry.contentOffset.y + geometry.contentInsets.top
                let range = geometry.contentSize.height + geometry.contentInsets.top
                    + geometry.contentInsets.bottom - geometry.containerSize.height
                let progress = min(1, max(0, distance / max(1, range)))
                return [Double(min(149, max(111, distance))), Double((progress * 1024).rounded() / 1024)]
            } action: { _, values in
                if season == nil { dashboardScrollProgress = values[1] }
                guard graphID == nil, !editing else { return }
                setCompactProfile(values[0] > (compactProfile ? 112 : 148))
            }
        }
        .task(id: wantsTelemetry ? telemetryYear : nil) {
            guard wantsTelemetry, telemetry[telemetryYear] == nil else { return }
            let year = telemetryYear
            let result = await HomeSessionArchive.profileTelemetry(year: year, driver: driver,
                                                                   events: archive.events, serverURL: serverURL)
            if !Task.isCancelled { telemetry[year] = result }
        }
    }

    private func setCompactProfile(_ compact: Bool) {
        guard compact != compactProfile else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { compactProfile = compact }
    }

    private func widgetHeight(_ widget: HomeDriverWidget) -> CGFloat {
        HomeDashboardPlacement.height(widget.heightUnits)
    }

    private func dashboardTile(_ widget: HomeDriverWidget, season: HomeDriverArchive.Season?,
                               summary: HomeDriverSportingHistory.Summary?,
                               points: [HomeDriverPointsChart.Point]) -> some View {
        let floating = interaction?.widget.key == widget.key && interaction?.resizing == false
        return sizedDashboardContent(widget, season: season, summary: summary, points: points)
            .allowsHitTesting(draft == nil)
            .overlay {
                if draft != nil, widget.supportsVersus, interaction == nil {
                    Button { versusSettingsKey = widget.key } label: {
                        Rectangle().fill(.clear).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Réglages Versus · \(widget.title)")
                }
            }
            .overlay(alignment: .topTrailing) {
                if draft != nil, versusIsEnabled(widget), interaction == nil {
                    Image(systemName: "person.2.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.cyan)
                        .frame(width: 22, height: 22)
                        .modifier(HomeGlass(radius: 11, clear: true))
                        .offset(y: -6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: widgetHeight(widget), maxHeight: .infinity, alignment: .topLeading)
            .opacity(floating ? 0 : 1)
            .overlay(alignment: .topLeading) {
                if draft != nil, interaction == nil {
                    Button {
                        withAnimation(dashboardAnimation) { draft?.removeAll { $0.key == widget.key } }
                    } label: {
                        HomeDashboardEditHandle(symbol: "minus")
                    }
                    .buttonStyle(.plain)
                    .offset(x: -12, y: -25)
                    .accessibilityLabel("Retirer \(widget.title)")
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if draft != nil, interaction == nil {
                    let dx = tileFrames[widget.key].map { HomeDashboardPlacement.resizeOffset(for: $0, grid: gridFrame) } ?? -16
                    HomeDashboardEditHandle(symbol: "arrow.up.left.and.arrow.down.right")
                        .offset(x: dx, y: 12)
                        .allowsHitTesting(false)
                        .accessibilityLabel("Redimensionner \(widget.title)")
                        .accessibilityAction(named: Text("Agrandir")) { adjustWidget(widget, by: 1) }
                        .accessibilityAction(named: Text("Réduire")) { adjustWidget(widget, by: -1) }
                        .accessibilityAction(named: Text("Monter")) { shiftWidget(widget.key, by: -1) }
                        .accessibilityAction(named: Text("Descendre")) { shiftWidget(widget.key, by: 1) }
                        .transition(.opacity)
                }
            }
    }

    private func fitDriverDashboard() {
        guard let draft, interaction == nil else { return }
        let fitted = HomeDashboardPlacement.autofit(draft, frames: tileFrames, grid: gridFrame, gap: tileGap)
        HomeHaptics.selection()
        withAnimation(dashboardAnimation) { self.draft = fitted }
    }

    private func beginDashboardGesture(at point: CGPoint, resizing: Bool) {
        if draft == nil { startDashboardEditing() }
        guard let draft, let active = HomeDashboardPlacement.begin(at: point, resizing: resizing,
                  cards: draft, frames: tileFrames, grid: gridFrame, gap: tileGap) else { return }
        HomeHaptics.selection()
        withAnimation(dashboardAnimation) {
            interaction = active
            self.draft = active.placement(for: active.widget)
        }
    }

    private func updateInteraction(translation: CGSize) {
        guard var active = interaction else { return }
        active.translation = translation
        interaction = active
        if active.resizing {
            guard let revised = active.resized(in: gridFrame.width, gap: tileGap),
                  let current = draft?.first(where: { $0.key == revised.key }),
                  current.span != revised.span || current.heightUnits != revised.heightUnits else { return }
            HomeHaptics.selection()
            withAnimation(dashboardAnimation) { draft = active.placement(for: revised) }
        } else {
            placeWidget(active)
        }
    }

    private func endDashboardGesture(at _: CGPoint, cancelled: Bool) {
        guard let active = interaction else { return }
        withAnimation(dashboardAnimation) {
            if cancelled { draft = active.initialDraft }
            else {
                if !active.resizing { placeWidget(active) }
                if let draft { self.draft = HomeDashboardPlacement.commit(draft, preferred: active.widget.key) }
            }
            interaction = nil
        }
    }

    private func interactionPreview(_ active: HomeDashboardInteraction, origin: CGPoint,
                                    season: HomeDriverArchive.Season?, summary: HomeDriverSportingHistory.Summary?,
                                    points: [HomeDriverPointsChart.Point]) -> some View {
        HomeDashboardDragPreview(active: active, frame: tileFrames[active.widget.key], origin: origin) {
            sizedDashboardContent(active.widget, season: season, summary: summary, points: points)
        }
    }

    private func placeWidget(_ active: HomeDashboardInteraction) {
        guard let updated = active.moved(in: gridFrame, gap: tileGap) else { return }
        withAnimation(dashboardAnimation) {
            interaction = updated
            draft = updated.placement(for: updated.widget)
        }
    }

    private func adjustWidget(_ widget: HomeDriverWidget, by delta: Int) {
        guard let index = draft?.firstIndex(where: { $0.key == widget.key }) else { return }
        withAnimation(dashboardAnimation) { draft?[index] = HomeDashboardPlacement.adjust(widget, by: delta) }
    }

    private struct TelemetryTarget: Hashable {
        let id: String
        let year: Int
    }

    private struct ComparisonRequest {
        let participations: [String]
        let history: [String]
        let telemetry: [TelemetryTarget]
    }

    private var savedOpponentSelections: [String: [String]] {
        (try? JSONDecoder().decode([String: [String]].self, from: savedOpponents)) ?? [:]
    }

    private var profileOpponentIDs: [String] {
        if homeDashboardDebugEnabled, draft == nil {
            guard debugRank == 2, let year = archive.events.last?.year else { return [] }
            return [1, 3].compactMap { rank in
                archive.drivers.first { candidate in
                    candidate.id != driver.id &&
                        candidate.seasons.first { $0.year == year }?.positionText.flatMap(Int.init) == rank
                }?.id
            }
        }
        if let ids = draftOpponents ?? savedOpponentSelections[driver.id] { return ids }
        var seen: Set<String> = [driver.id]
        let legacy = (draft ?? dashboard).flatMap { $0.opponents?[driver.id] ?? [] }
        return Array(legacy.filter { seen.insert($0).inserted }.prefix(2))
    }

    private var versusFlags: [String: [String: Bool]] {
        (try? JSONDecoder().decode([String: [String: Bool]].self, from: savedVersusFlags)) ?? [:]
    }

    private func versusIsEnabled(_ widget: HomeDriverWidget) -> Bool {
        if homeDashboardDebugEnabled, draft == nil { return widget.supportsVersus && debugRank == 2 }
        if draft == nil, let saved = versusFlags[driver.id]?[widget.key] { return saved }
        return widget.versusEnabled?[driver.id] ?? !(widget.opponents?[driver.id] ?? []).isEmpty
    }

    private func opponentIDs(for widget: HomeDriverWidget) -> [String] {
        versusIsEnabled(widget) ? profileOpponentIDs : []
    }

    private func toggleVersus(_ widget: HomeDriverWidget) {
        guard let index = draft?.firstIndex(where: { $0.key == widget.key }) else { return }
        withAnimation(dashboardAnimation) {
            var settings = widget.versusEnabled ?? [:]
            settings[driver.id] = !versusIsEnabled(widget)
            draft?[index].versusEnabled = settings
        }
    }

    private var versusPeriods: [String: [String: Bool]] {
        (try? JSONDecoder().decode([String: [String: Bool]].self, from: savedVersusPeriods)) ?? [:]
    }

    private func usesCommonYears(_ widget: HomeDriverWidget) -> Bool {
        if homeDashboardDebugEnabled, draft == nil { return false }
        if draft == nil, let saved = versusPeriods[driver.id]?[widget.key] { return saved }
        return widget.commonYearsOnly?[driver.id] == true
    }

    private var debugRank: Int? {
        guard let year = archive.events.last?.year else { return nil }
        return driver.seasons.first { $0.year == year }?.positionText.flatMap(Int.init)
    }

    private func startDashboardEditing() {
        guard draft == nil else { return }
        shownMetric = nil
        openedEvent = nil
        let cards = dashboard.map { widget in
            var widget = widget
            var enabled = widget.versusEnabled ?? [:]
            enabled[driver.id] = versusIsEnabled(widget)
            widget.versusEnabled = enabled
            var preferences = widget.commonYearsOnly ?? [:]
            preferences[driver.id] = usesCommonYears(widget)
            widget.commonYearsOnly = preferences
            return widget
        }
        let opponents = profileOpponentIDs
        withAnimation(dashboardAnimation) {
            draftOpponents = opponents
            draft = cards
        }
    }

    private func versusCardSettings(_ widget: HomeDriverWidget, panelDrag: HomePanelDrag) -> some View {
        let enabled = versusIsEnabled(widget)
        return VStack(alignment: .leading, spacing: 16) {
            Text(widget.title)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)

            Toggle("Afficher le Versus", isOn: Binding(
                get: { versusIsEnabled(widget) },
                set: { if $0 != versusIsEnabled(widget) { toggleVersus(widget) } }
            ))
            Toggle("Années en commun uniquement", isOn: Binding(
                get: { usesCommonYears(widget) },
                set: { common in
                    guard let index = draft?.firstIndex(where: { $0.key == widget.key }),
                          versusIsEnabled(widget) else { return }
                    var settings = draft?[index].commonYearsOnly ?? [:]
                    settings[driver.id] = common
                    draft?[index].commonYearsOnly = settings
                }
            ))
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.5)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .simultaneousGesture(panelDrag)
    }

    private func versusDrivers(for widget: HomeDriverWidget) -> [Driver] {
        [driver] + opponentIDs(for: widget).compactMap { id in archive.drivers.first { $0.id == id } }
    }

    private func racingYears(_ candidate: Driver) -> Set<Int> {
        Set(candidate.seasons.filter { $0.totalRaceStarts > 0 }.map(\.year))
    }

    private func comparisonYears(for widget: HomeDriverWidget, drivers: [Driver],
                                 season: HomeDriverArchive.Season?) -> Set<Int>? {
        let selectedYears = season.map { Set([$0.year]) }
        guard usesCommonYears(widget) else { return selectedYears }
        let common = drivers.dropFirst().reduce(racingYears(driver)) { $0.intersection(racingYears($1)) }
        return selectedYears.map { common.intersection($0) } ?? common
    }

    private var comparisonRequest: ComparisonRequest {
        let widgets = draft ?? dashboard
        let history = widgets.filter { widget in
            (widget.metric?.needsResults == true || (selectedSeason == nil && widget.graph?.seasonResultMetric != nil))
                && widget.metric != .duels
        }.flatMap { opponentIDs(for: $0) }
        var raceOpponents: Set<String> = []
        for widget in widgets where !opponentIDs(for: widget).isEmpty {
            let graphUsesRaces = widget.graph.map { !$0.alwaysBySeason } ?? false
            if widget.metric == .duels || graphUsesRaces || (selectedSeason != nil && widget.id == "races") {
                let candidates = versusDrivers(for: widget)
                let years = comparisonYears(for: widget, drivers: candidates, season: selectedSeason)
                for candidate in candidates.dropFirst() {
                    if years.map({ !racingYears(candidate).isDisjoint(with: $0) }) ?? true {
                        raceOpponents.insert(candidate.id)
                    }
                }
            }
        }
        var targets: Set<TelemetryTarget> = []
        for widget in widgets where widget.requiresLiveTiming && !opponentIDs(for: widget).isEmpty {
            let candidates = versusDrivers(for: widget)
            let years = comparisonYears(for: widget, drivers: candidates, season: selectedSeason)
            for candidate in candidates {
                let raced = racingYears(candidate)
                for year in (years ?? raced).intersection(raced) where year >= 2018 {
                    targets.insert(TelemetryTarget(id: candidate.id, year: year))
                }
            }
        }
        return ComparisonRequest(participations: raceOpponents.sorted(), history: Set(history).sorted(), telemetry: targets.sorted {
            ($0.year, $0.id) > ($1.year, $1.id)
        })
    }

    private func versusPicker(drag: HomePanelDrag, scrollDrag: HomePanelDrag,
                              atTop: Binding<Bool>, dismiss: @escaping () -> Void) -> some View {
        let selected = profileOpponentIDs
        let candidates = archive.drivers.filter { candidate in
            candidate.id != driver.id && candidate.totalRaceStarts > 0
                && (versusQuery.isEmpty || candidate.fullName.localizedStandardContains(versusQuery)
                    || candidate.name.localizedStandardContains(versusQuery))
        }.sorted { first, second in
            let firstIndex = selected.firstIndex(of: first.id) ?? 2
            let secondIndex = selected.firstIndex(of: second.id) ?? 2
            return (firstIndex, first.name, first.id) < (secondIndex, second.name, second.id)
        }
        let year = Calendar.current.component(.year, from: .now)
        let grouped = Dictionary(grouping: candidates) { candidate in
            candidate.seasons.contains { $0.year == year }
        }
        let current = grouped[true] ?? []
        let former = grouped[false] ?? []
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Adversaires du profil").font(.headline)
                    let names = selected.compactMap { id in archive.drivers.first { $0.id == id }?.name }
                    Text(names.isEmpty ? "Adversaires · 0/2" : names.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                Button(action: dismiss) {
                    Image(systemName: "checkmark").frame(width: 40, height: 40)
                        .modifier(HomeGlass(radius: 20, clear: true))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Terminer le choix des adversaires")
            }
            .contentShape(Rectangle())
            .gesture(drag)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Rechercher un pilote", text: $versusQuery)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 40)
            .modifier(HomeGlass(radius: 20))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text("Saison \(year)").font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary).padding(.vertical, 8)
                    if current.isEmpty {
                        Text("Aucun pilote trouvé").font(.subheadline).foregroundStyle(.secondary)
                            .padding(.bottom, 8)
                    }
                    ForEach(current) { candidate in
                        opponentRow(candidate, selected: selected)
                    }
                    Button {
                        withAnimation(dashboardAnimation) { showsFormerOpponents.toggle() }
                    } label: {
                        Label(showsFormerOpponents ? "Masquer les anciens pilotes" : "Afficher les anciens pilotes",
                              systemImage: showsFormerOpponents ? "chevron.up" : "chevron.down")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.blue)
                    if showsFormerOpponents {
                        if former.isEmpty {
                            Text("Aucun ancien pilote trouvé").font(.subheadline).foregroundStyle(.secondary)
                        }
                        ForEach(former) { candidate in
                            opponentRow(candidate, selected: selected)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y <= -geometry.contentInsets.top + 1
            } action: { _, top in atTop.wrappedValue = top }
            .simultaneousGesture(scrollDrag)
        }
        .padding(.horizontal, 20)
    }

    private func opponentRow(_ candidate: Driver, selected: [String]) -> some View {
        let checked = selected.contains(candidate.id)
        return VStack(spacing: 0) {
            Button {
                let existing = profileOpponentIDs
                guard existing.contains(candidate.id) || existing.count < 2 else { return }
                draftOpponents = existing.contains(candidate.id) ? existing.filter { $0 != candidate.id }
                    : existing + [candidate.id]
            } label: {
                HStack {
                    Text(candidate.name)
                    Spacer()
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(checked ? Color.blue : Color.secondary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!checked && selected.count == 2)
            Divider()
        }
    }

    private func telemetryValue(_ item: HomeDriverTelemetryCard, samples: [HomeSessionArchive.ProfileTelemetry]) -> Double? {
        switch item {
        case .bestStop: return samples.compactMap(\.stop).min()
        case .bestLap: return samples.compactMap(\.best).min()
        case .medianLap: return samples.compactMap(\.median).min()
        case .medianStop:
            let stops = samples.flatMap(\.stops).sorted()
            guard !stops.isEmpty else { return nil }
            return (stops[stops.count / 2] + stops[(stops.count - 1) / 2]) / 2
        }
    }

    private func telemetryText(_ item: HomeDriverTelemetryCard, value: Double?) -> String {
        guard let value else { return "—" }
        return item.usesStops ? "\(value.formatted(.number.precision(.fractionLength(3)))) s"
            : HomeSessionArchive.formatted(value)
    }

    private func comparisonValue(_ widget: HomeDriverWidget, candidate: Driver, years: Set<Int>?) -> Double? {
        if let item = widget.telemetry {
            let raced = racingYears(candidate)
            let availableYears = (years ?? raced).intersection(raced).filter { $0 >= 2018 }
            let samples: [[HomeSessionArchive.ProfileTelemetry]] = availableYears.compactMap { year in
                versusTelemetry[year]?[candidate.id]
            }
            guard samples.count == availableYears.count else { return nil }
            return telemetryValue(item, samples: samples.flatMap { $0 })
        }
        guard let metric = widget.metric else { return nil }
        if metric.needsResults {
            return history(for: candidate)?.numeric(metric, years: years)
        }
        if metric.isCareerCumulative, let season = selectedSeason {
            if years?.isEmpty == true { return nil }
            return metric.value(candidate, through: season.year)
        }
        guard let years else { return metric.value(candidate) }
        return metric.value(candidate, years: years)
    }

    private struct VersusRow: Identifiable {
        let driver: Driver
        let value: Double?
        var id: String { driver.id }
    }

    private func versusValues(_ widget: HomeDriverWidget, season: HomeDriverArchive.Season?) -> some View {
        let candidates = versusDrivers(for: widget)
        let years = comparisonYears(for: widget, drivers: candidates, season: season)
        let rows = candidates.map { candidate in
            VersusRow(driver: candidate, value: comparisonValue(widget, candidate: candidate, years: years))
        }
        let scores = rows.compactMap(\.value)
        let best: Double?
        if widget.telemetry != nil || widget.metric?.ascending == true {
            best = scores.min()
        } else if widget.metric?.highlightsVersusBest == true {
            best = scores.max()
        } else {
            best = nil
        }
        let primary = rows.first?.value
        let primaryWins = primary != nil && primary == best && scores.count > 1
        return HomeDriverVersusValuesLayout {
            rollingVersusValue(widget, value: primary, alignment: .leading)
                .font(.title3.weight(widget.telemetry == nil ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(primaryWins ? Color.red : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.42)

            VStack(alignment: .trailing, spacing: 1) {
                ForEach(Array(rows.dropFirst())) { row in
                    let wins = row.value != nil && row.value == best && scores.count > 1
                    HStack(spacing: 3) {
                        Text(driverInitials(row.driver)).foregroundStyle(.secondary)
                        rollingVersusValue(widget, value: row.value, alignment: .trailing)
                            .monospacedDigit()
                            .foregroundStyle(wins ? Color.red : Color.primary)
                    }
                    .font(.caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .accessibilityLabel(row.driver.name + ", " + versusDisplay(widget, value: row.value))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHint(years?.isEmpty == true ? "Aucune saison commune" : "")
    }

    private func driverInitials(_ candidate: Driver) -> String {
        let words = candidate.name.split(whereSeparator: \.isWhitespace)
        let initials = [words.first?.first, words.count > 1 ? words.last?.first : nil].compactMap { $0 }
        return String(initials).uppercased()
    }

    private func versusDisplay(_ widget: HomeDriverWidget, value: Double?) -> String {
        widget.telemetry.map { telemetryText($0, value: value) } ?? widget.metric?.formatted(value) ?? "—"
    }

    private func rollingVersusValue(_ widget: HomeDriverWidget, value: Double?, alignment: Alignment) -> some View {
        HomeRollingNumber(value: value, step: widget.telemetry == nil ? (widget.metric?.rollingStep ?? 1) : 0.001,
                          alignment: alignment) { versusDisplay(widget, value: $0) }
    }

    private func isBareGraph(_ widget: HomeDriverWidget) -> Bool {
        draft == nil && widget.span == 6 && widget.graph != nil
    }

    @ViewBuilder
    private func sizedDashboardContent(_ widget: HomeDriverWidget, season: HomeDriverArchive.Season?,
                                       summary: HomeDriverSportingHistory.Summary?,
                                       points: [HomeDriverPointsChart.Point]) -> some View {
        let compares = !opponentIDs(for: widget).isEmpty
        if isBareGraph(widget) {
            dashboardContent(widget, season: season, summary: summary, points: points, compares: compares)
                .frame(height: widgetHeight(widget), alignment: .topLeading)
        } else {
            dashboardContent(widget, season: season, summary: summary, points: points, compares: false)
                .opacity(compares ? 0 : 1)
                .allowsHitTesting(!compares)
                .accessibilityHidden(compares)
                .overlay {
                    if compares {
                        dashboardContent(widget, season: season, summary: summary, points: points, compares: true)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .clipped()
                    }
                }
        }
    }

    @ViewBuilder
    private func dashboardContent(_ widget: HomeDriverWidget, season: HomeDriverArchive.Season?,
                                  summary: HomeDriverSportingHistory.Summary?, points: [HomeDriverPointsChart.Point], compares: Bool) -> some View {
        if let graph = widget.graph {
            dashboardGraph(graph, widget: widget, season: season, points: points, compares: compares)
        } else if let item = widget.telemetry {
            statCard(widget.title, icon: item.usesStops ? "timer" : "stopwatch",
                     minimumHeight: widgetHeight(widget), pinsValue: true) {
                if compares {
                    Text(season.map { String($0.year) } ?? "LiveTiming depuis 2018")
                        .font(.caption2).foregroundStyle(.secondary)
                    versusValues(widget, season: season)
                } else if let samples = telemetry[telemetryYear] {
                    Text(String(telemetryYear)).font(.caption2).foregroundStyle(.secondary)
                    HomeRollingNumber(value: telemetryValue(item, samples: samples), step: 0.001) {
                        telemetryText(item, value: $0)
                    }
                    .font(.title3.monospacedDigit())
                } else if canUseTelemetry {
                    ProgressView()
                } else {
                    Text("LiveTiming indisponible").font(.caption)
                }
            }
        } else if let metric = widget.metric {
            if compares, metric == .circuit || metric == .duels {
                statCard(widget.title, icon: metric.icon, minimumHeight: widgetHeight(widget)) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            if metric == .circuit { circuitVersus(widget, season: season) }
                            else { directDuels(widget, season: season) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                metricButton(metric) {
                    statCard(widget.title, icon: metric.icon, minimumHeight: widgetHeight(widget),
                             pinsValue: metric != .circuit && metric != .duels) {
                        if compares { versusValues(widget, season: season) }
                        else { metricValue(metric, season: season, summary: summary) }
                    }
                }
            }
        } else if compares {
            statCard(widget.title, icon: "flag.checkered", minimumHeight: widgetHeight(widget)) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) { raceVersus(widget, season: season) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else if let season, let entries {
            racesCard(season: season, entries: entries, minimumHeight: widgetHeight(widget))
        } else {
            statCard(widget.title, icon: "flag.checkered") {
                if season == nil {
                    Text("Disponible en vue saison").font(.caption).foregroundStyle(.secondary)
                } else if entryLoadFailed {
                    Text("Résultats détaillés indisponibles").font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
        }
    }

    @ViewBuilder
    private func dashboardGraph(_ graph: HomeDriverGraph, widget: HomeDriverWidget,
                                season: HomeDriverArchive.Season?, points: [HomeDriverPointsChart.Point], compares: Bool) -> some View {
        let title = graph == .points ? "Points marqués" : widget.title
        if !isBareGraph(widget) {
            statCard(title, icon: "chart.xyaxis.line", minimumHeight: widgetHeight(widget)) {
                dashboardGraphContent(graph, widget: widget, season: season, points: points, showsTitle: false, compares: compares)
            }
        } else {
            dashboardGraphContent(graph, widget: widget, season: season, points: points, showsTitle: true, compares: compares)
        }
    }

    @ViewBuilder
    private func dashboardGraphContent(_ graph: HomeDriverGraph, widget: HomeDriverWidget,
                                       season: HomeDriverArchive.Season?, points: [HomeDriverPointsChart.Point],
                                       showsTitle: Bool, compares: Bool) -> some View {
        if graph == .points, !compares, draft == nil, !points.isEmpty {
            HomeDriverPointsChart(points: points, seasonYear: season?.year,
                                  blurHeight: showsTitle ? resultsFade.height : 0,
                                  height: max(112, widgetHeight(widget) - 66), showsTitle: showsTitle,
                                  fullWidth: widget.span == 6,
                                  openEvent: { if draft == nil { openedEvent = $0 } })
        } else {
            VStack(alignment: .leading, spacing: 4) {
                if showsTitle {
                    Text(graph == .points ? "Points marqués" : widget.title)
                        .font(.subheadline.weight(.semibold))
                }
                if graph == .points, !compares {
                    if !points.isEmpty {
                        HomeDriverDashboardGraph(samples: points.map {
                            .init(label: $0.label, value: $0.points, colour: $0.colour)
                        }, colour: graphColour, byGrandPrix: season != nil, fullWidth: widget.span == 6)
                        .frame(height: max(92, widgetHeight(widget) - 53))
                    } else if entryLoadFailed {
                        Text("Données indisponibles").font(.caption)
                    } else {
                        ProgressView()
                    }
                } else {
                    supplementaryGraph(graph, widget: widget, season: season, compares: compares)
                }
            }
            .modifier(HomeDriverProfileScrollBlur(height: showsTitle ? resultsFade.height : 0))
        }
    }

    private func supplementaryGraph(_ graph: HomeDriverGraph, widget: HomeDriverWidget,
                                    season: HomeDriverArchive.Season?, compares: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if compares {
                comparisonGraph(graph, widget: widget, season: season)
            } else {
                if widget.requiresLiveTiming {
                    Text(String(telemetryYear)).font(.caption2).foregroundStyle(.secondary)
                }
                HomeDriverDashboardGraph(samples: graphSamples(graph, season: season), colour: graphColour,
                                     lowerIsBetter: [.finishes, .championship, .pace, .pit].contains(graph)
                                         || (graph == .poles && season != nil),
                                     byGrandPrix: graphByGrandPrix(graph, season: season), fullWidth: widget.span == 6)
                    .frame(height: isBareGraph(widget) ? nil : max(92, widgetHeight(widget) - 53))
            }
        }
    }

    private struct ComparisonAxis {
        let labels: [String]
        let years: [Int]
        let values: [[Double?]]
        var eventIDs: [Int?] = []
    }

    private func archiveComparisonAxis(_ graph: HomeDriverGraph, candidates: [Driver],
                                       season: HomeDriverArchive.Season?, years: Set<Int>?, cumulative: Bool) -> ComparisonAxis {
        if let season, !graph.alwaysBySeason {
            let events = archive.events.filter { $0.year == season.year }.sorted { $0.round < $1.round }
            let values = candidates.map { candidate in
                let results = participationByRace(candidate)
                var total = 0.0
                return events.map { event -> Double? in
                    guard let value = results[event.id].flatMap(graph.raceValue) else { return nil }
                    total += value
                    return graph == .points && cumulative ? total : value
                }
            }
            return ComparisonAxis(labels: events.map { $0.flag ?? "🏁" }, years: events.map(\.year),
                                  values: values, eventIDs: events.map { Optional($0.id) })
        }
        let seasons = (years ?? candidates.reduce(into: Set<Int>()) { $0.formUnion(racingYears($1)) }).sorted()
        let values = candidates.map { candidate in
            let byYear = Dictionary(uniqueKeysWithValues: candidate.seasons.filter { $0.totalRaceStarts > 0 }
                .map { ($0.year, $0) })
            let history = history(for: candidate)
            var total = 0.0
            return seasons.map { year -> Double? in
                guard let record = byYear[year], let value = graph.seasonValue(record, history: history) else { return nil }
                total += value
                return graph == .points && cumulative ? total : value
            }
        }
        return ComparisonAxis(labels: seasons.map { String($0) }, years: seasons, values: values)
    }

    private func participationByRace(_ candidate: Driver) -> [Int: HomeDriverArchive.Participation] {
        let results = candidate.id == driver.id ? entries : opponentEntries[candidate.id]
        return Dictionary(uniqueKeysWithValues: (results ?? []).map { ($0.raceId, $0) })
    }

    private func history(for candidate: Driver) -> HomeDriverSportingHistory? {
        candidate.id == driver.id ? sportingHistory : opponentHistories[candidate.id]
    }

    @ViewBuilder
    private func circuitVersus(_ widget: HomeDriverWidget, season: HomeDriverArchive.Season?) -> some View {
        let candidates = versusDrivers(for: widget)
        let years = comparisonYears(for: widget, drivers: candidates, season: season)
        if years?.isEmpty == true {
            Text("Aucune saison commune").font(.caption).foregroundStyle(.secondary)
        } else if let reference = sportingHistory?.bestCircuit(years: years) {
            let records = candidates.map { candidate in
                candidate.id == driver.id ? reference : history(for: candidate)?.circuitRecord(reference.id, years: years)
            }
            Text(reference.name).font(.headline)
            Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 4) {
                GridRow {
                    Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                    ForEach(candidates) { candidate in
                        Text(driverInitials(candidate))
                            .fontWeight(.semibold)
                            .foregroundStyle(candidate.id == driver.id ? Color.white : Color.secondary)
                            .accessibilityLabel(candidate.name)
                            .accessibilityAddTraits(.isHeader)
                    }
                }

                circuitVersusRow("Départs", values: records.map { $0.map { Double($0.starts) } }, ranked: false)
                circuitVersusRow("Victoires", values: records.map { $0.map { Double($0.wins) } })
                circuitVersusRow("Podiums", values: records.map { $0.map { Double($0.podiums) } })
                circuitVersusRow("Points marqués", values: records.map { $0?.points })
            }
            .font(.caption)
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("Aucun meilleur circuit disponible").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func circuitVersusRow(_ title: String, values: [Double?], ranked: Bool = true) -> some View {
        let available = values.compactMap { $0 }
        let best = ranked && available.count > 1 ? available.max() : nil
        return GridRow {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .gridColumnAlignment(.leading)
            ForEach(values.indices, id: \.self) { index in
                let value = values[index]
                let wins = value != nil && value == best
                HomeRollingNumber(value: value, step: ranked && title == "Points marqués" ? 0.001 : 1,
                                  alignment: .trailing) {
                    $0?.formatted(.number.precision(.fractionLength(0...3))) ?? "—"
                }
                    .fontWeight(wins ? .bold : .regular)
                    .foregroundStyle(index == 0 ? Color.white : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
    }

    @ViewBuilder
    private func directDuels(_ widget: HomeDriverWidget, season: HomeDriverArchive.Season?) -> some View {
        let candidates = versusDrivers(for: widget)
        let years = comparisonYears(for: widget, drivers: candidates, season: season)
        let primary = participationByRace(driver)
        Text("Face-à-face en qualifications et en course")
            .font(.caption).foregroundStyle(.secondary)
        if years?.isEmpty == true {
            Text("Aucune saison commune").font(.caption).foregroundStyle(.secondary)
        } else {
            let events = archive.events.filter { years?.contains($0.year) ?? true }
            ForEach(Array(candidates.dropFirst())) { candidate in
                let opponent = participationByRace(candidate)
                let duel = events.reduce(into: HomeDriverSportingHistory.Duel(id: candidate.id, name: candidate.name, firstMeeting: "")) { duel, event in
                    if let left = HomeDriverSportingHistory.versusRank(primary[event.id], session: .qualifying),
                       let right = HomeDriverSportingHistory.versusRank(opponent[event.id], session: .qualifying) {
                        duel.qualifying.compare(left, right)
                    }
                    if let left = HomeDriverSportingHistory.versusRank(primary[event.id], session: .race),
                       let right = HomeDriverSportingHistory.versusRank(opponent[event.id], session: .race) {
                        duel.race.compare(left, right)
                    }
                }
                let count = duel.race.ahead + duel.race.behind + duel.race.tied
                    + duel.qualifying.ahead + duel.qualifying.behind + duel.qualifying.tied
                if count > 0 {
                    HomeDriverDuelRow(duel: duel, openDriver: showDriver, linksEnabled: false)
                }
            }
        }
    }

    @ViewBuilder
    private func raceVersus(_ widget: HomeDriverWidget, season: HomeDriverArchive.Season?) -> some View {
        if let season {
            let candidates = versusDrivers(for: widget)
            let years = comparisonYears(for: widget, drivers: candidates, season: season)
            if years?.isEmpty == true {
                Text("Aucune saison commune").font(.caption).foregroundStyle(.secondary)
            } else {
                let results = candidates.map { participationByRace($0) }
                let events = archive.events.filter { event in
                    event.year == season.year && results.contains { $0[event.id] != nil }
                }.sorted { $0.round < $1.round }
                if events.isEmpty {
                    Text("Résultats indisponibles").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(events, id: \.id) { event in
                    DisclosureGroup("\(event.round). \(event.name)") {
                        ForEach(candidates.indices, id: \.self) { index in
                            let entry = results[index][event.id]
                            let result = entry?.sessions[.race]?.first
                            let position = HomeDriverSportingHistory.versusRank(entry, session: .race).map { "P\($0)" }
                                ?? result?.positionText ?? "—"
                            let points = entry.flatMap { HomeDriverGraph.points.raceValue($0) }
                                .map { " · \($0.formatted()) pt" } ?? ""
                            LabeledContent(candidates[index].name, value: position + points)
                        }
                    }
                }
            }
        } else {
            Text("Sélectionne une saison pour comparer les résultats par Grand Prix.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func telemetryComparisonAxis(_ graph: HomeDriverGraph, candidates: [Driver],
                                         season: HomeDriverArchive.Season?, years: Set<Int>?) -> ComparisonAxis {
        func value(_ sample: HomeSessionArchive.ProfileTelemetry) -> Double? {
            graph == .pit ? sample.stop : sample.median
        }
        if let season {
            let samples = candidates.map { versusTelemetry[season.year]?[$0.id] ?? [] }
            let races = Dictionary(samples.flatMap { $0 }.map { ($0.sessionKey, $0) },
                                   uniquingKeysWith: { first, _ in first })
                .values.sorted { ($0.date, $0.sessionKey) < ($1.date, $1.sessionKey) }
            let values = samples.map { driverSamples in
                let bySession = Dictionary(driverSamples.map { ($0.sessionKey, $0) },
                                           uniquingKeysWith: { first, _ in first })
                return races.map { bySession[$0.sessionKey].flatMap(value) }
            }
            let eventIDs = Dictionary(archive.events.filter { $0.year == season.year }.map { ($0.date, $0.id) },
                                      uniquingKeysWith: { first, _ in first })
            return ComparisonAxis(labels: races.map(\.label), years: races.map { _ in season.year }, values: values,
                                  eventIDs: races.map { eventIDs[String($0.date.prefix(10))] })
        }
        let eligible = years ?? candidates.reduce(into: Set<Int>()) { $0.formUnion(racingYears($1)) }
        let seasons = eligible.filter { $0 >= 2018 }.sorted()
        let values = candidates.map { candidate in
            seasons.map { year -> Double? in
                let values = (versusTelemetry[year]?[candidate.id] ?? []).compactMap(value).sorted()
                guard !values.isEmpty else { return nil }
                let middle = values.count / 2
                return (values[middle] + values[(values.count - 1) / 2]) / 2
            }
        }
        return ComparisonAxis(labels: seasons.map { String($0) }, years: seasons, values: values)
    }

    @ViewBuilder
    private func comparisonGraph(_ graph: HomeDriverGraph, widget: HomeDriverWidget,
                                 season: HomeDriverArchive.Season?) -> some View {
        let candidates = versusDrivers(for: widget)
        let years = comparisonYears(for: widget, drivers: candidates, season: season)
        VStack(alignment: .leading, spacing: 4) {
            let cumulative = cumulativePointCharts.contains(widget.key)
            let axis = years?.isEmpty == true
                ? ComparisonAxis(labels: [], years: [], values: candidates.map { _ in [] })
                : (graph.usesLiveTiming
                    ? telemetryComparisonAxis(graph, candidates: candidates, season: season, years: years)
                    : archiveComparisonAxis(graph, candidates: candidates, season: season, years: years, cumulative: cumulative))
            let referenceStyles = versusStyles(for: candidates, year: season?.year)
            let styles = chartVersusStyles(candidates: candidates, axis: axis)
            let series = candidates.indices.map { index in
                HomeDriverDashboardGraph.Series(id: candidates[index].id, colour: referenceStyles[index].colour,
                                                values: axis.values[index], styles: styles.map { $0[index] })
            }
            let primary = axis.values.first ?? []
            if graph == .points {
                Button {
                    if cumulative {
                        cumulativePointCharts.remove(widget.key)
                    } else {
                        cumulativePointCharts.insert(widget.key)
                    }
                } label: {
                    Label("Cumul", systemImage: cumulative ? "checkmark.circle.fill" : "plus.circle")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .disabled(draft != nil)
            } else if graph.usesLiveTiming, season == nil {
                Text("Médiane des Grands Prix par saison · s").font(.caption2).foregroundStyle(.secondary)
            }
            let samples = axis.labels.indices.map { index in
                HomeDriverDashboardGraph.Sample(label: axis.labels[index], value: primary[index],
                                                colour: series[0].styles[index].colour)
            }
            HomeDriverDashboardGraph(samples: samples, colour: referenceStyles[0].colour, opponents: Array(series.dropFirst()),
                                     lowerIsBetter: [.finishes, .championship, .pace, .pit].contains(graph)
                                         || (graph == .poles && season != nil),
                                     byGrandPrix: season != nil && !graph.alwaysBySeason, primaryID: driver.id,
                                     noDataMessage: years?.isEmpty == true ? "Aucune saison commune" : "Données indisponibles",
                                     fullWidth: widget.span == 6)
        }
    }

    @ViewBuilder
    private func metricValue(_ metric: HomeDriverMetric, season: HomeDriverArchive.Season?,
                             summary: HomeDriverSportingHistory.Summary?) -> some View {
        switch metric {
        case .circuit:
            if let circuit = summary?.bestCircuit {
                Text(verbatim: circuit.name).font(.headline)
                LabeledContent("Victoires") { HomeRollingNumber(value: Double(circuit.wins), alignment: .trailing) }
                LabeledContent("Podiums") { HomeRollingNumber(value: Double(circuit.podiums), alignment: .trailing) }
                LabeledContent("Points marqués") {
                    HomeRollingNumber(value: circuit.points, step: 0.001, alignment: .trailing)
                }
                LabeledContent("Départs") { HomeRollingNumber(value: Double(circuit.starts), alignment: .trailing) }
            } else {
                Text("—")
            }
        case .duels:
            if let summary, !summary.duels.isEmpty {
                ForEach(summary.duels) { duel in
                    HomeDriverDuelRow(duel: duel, openDriver: showDriver, linksEnabled: false)
                }
            } else {
                Text("—")
            }
        default:
            let value = metric.needsResults
                ? sportingHistory?.numeric(metric, year: season?.year)
                : metric.value(driver, season: season)
            HomeRollingNumber(value: value, step: metric.rollingStep) { metric.formatted($0) }
                .font(.title3.weight(.semibold).monospacedDigit())
        }
    }

    private func racesCard(season: HomeDriverArchive.Season, entries: [HomeDriverArchive.Participation],
                           minimumHeight: CGFloat) -> some View {
        let participation = Dictionary(uniqueKeysWithValues: entries.map { ($0.raceId, $0) })
        let races = archive.events.filter { $0.year == season.year }.sorted { $0.round < $1.round }
        return statCard("Grands Prix", icon: "flag.checkered", minimumHeight: minimumHeight) {
            ForEach(races, id: \.id) { event in
                if let entry = participation[event.id] {
                    DisclosureGroup {
                        HomeDriverEventResults(entry: entry, archive: archive)
                    } label: {
                        Text(verbatim: "\(event.round). \(event.name)")
                    }
                }
            }
        }
    }

    private func graphSamples(_ graph: HomeDriverGraph, season: HomeDriverArchive.Season?)
        -> [HomeDriverDashboardGraph.Sample] {
        let colours = season == nil ? seasonColours : [:]
        if graph == .pace || graph == .pit {
            return (telemetry[telemetryYear] ?? []).map {
                .init(label: $0.label, value: graph == .pit ? $0.stop : $0.median, colour: colours[telemetryYear])
            }
        }
        if let season, !graph.alwaysBySeason {
            guard let entries else { return [] }
            let byEvent = Dictionary(uniqueKeysWithValues: entries.map { ($0.raceId, $0) })
            return archive.events.filter { $0.year == season.year }.sorted { $0.round < $1.round }.map { event in
                .init(label: event.flag ?? "🏁", value: byEvent[event.id].flatMap(graph.raceValue))
            }
        }
        return careerSeasons.sorted { $0.year < $1.year }.map { season in
            .init(label: String(season.year), value: graph.seasonValue(season, history: sportingHistory),
                  colour: colours[season.year])
        }
    }

    private func shiftWidget(_ id: String, by delta: Int) {
        guard let draft else { return }
        withAnimation(dashboardAnimation) { self.draft = HomeDashboardPlacement.shift(draft, key: id, by: delta) }
    }

    private func graphByGrandPrix(_ graph: HomeDriverGraph, season: HomeDriverArchive.Season?) -> Bool {
        if graph == .pace || graph == .pit { return true }
        return season != nil && graph != .championship && graph != .starts
    }

    private var graphColour: Color {
        let year = selectedSeason?.year ?? telemetryYear
        return seasonColours[year] ?? .gray
    }

    private func comparisonTeam(for candidate: Driver, year: Int?) -> String? {
        let seasons = candidate.seasons.filter { $0.totalRaceStarts > 0 }
        if let year {
            return seasons.first { $0.year == year }?.constructors.first
        }
        return seasons.max { $0.year < $1.year }?.constructors.first
    }

    private func chartVersusStyles(candidates: [Driver], axis: ComparisonAxis) -> [[HomeDriverVersusStyle]] {
        let races = candidates.map { participationByRace($0) }
        let yearByRace = Dictionary(uniqueKeysWithValues: archive.events.map { ($0.id, $0.year) })
        let seasonTeams = races.map { participations in
            var counts: [Int: [String: Int]] = [:]
            for (raceID, entry) in participations {
                guard let year = yearByRace[raceID], let team = constructor(for: entry) else { continue }
                counts[year, default: [:]][team, default: 0] += 1
            }
            return counts.compactMapValues { teams in
                teams.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
            }
        }
        return axis.years.enumerated().map { offset, year in
            let event = axis.eventIDs.indices.contains(offset) ? axis.eventIDs[offset] : nil
            let teams = candidates.indices.map { index in
                event.flatMap { constructor(for: races[index][$0]) }
                    ?? seasonTeams[index][year]
                    ?? comparisonTeam(for: candidates[index], year: year)
            }
            return versusStyles(for: candidates, teams: teams)
        }
    }

    private func constructor(for entry: HomeDriverArchive.Participation?) -> String? {
        guard let entry else { return nil }
        for session in [HomeDriverArchive.Participation.Session.race, .sprint, .qualifying, .grid] {
            if let team = entry.sessions[session]?.compactMap(\.constructorId).first { return team }
        }
        return nil
    }

    private func versusStyles(for candidates: [Driver], year: Int?) -> [HomeDriverVersusStyle] {
        versusStyles(for: candidates, teams: candidates.map { comparisonTeam(for: $0, year: year) })
    }

    private func versusStyles(for candidates: [Driver], teams: [String?]) -> [HomeDriverVersusStyle] {
        var seen: [String: Int] = [:]
        return candidates.enumerated().map { index, candidate in
            let team = teams[index]
            let colour = pointsColour(team ?? comparisonTeam(for: candidate, year: nil))
            guard let team else { return .init(colour: colour) }
            let previous = seen[team, default: 0]
            seen[team] = previous + 1
            guard index > 0, previous > 0 else { return .init(colour: colour) }
            return .init(colour: colour.mix(with: .black, by: previous == 1 ? 0.32 : 0.50),
                         dash: previous == 1 ? [5, 3] : [2, 3])
        }
    }

    private var versusLegend: some View {
        let candidates = [driver] + profileOpponentIDs.compactMap { id in archive.drivers.first { $0.id == id } }
        let styles = versusStyles(for: candidates, year: selectedSeason?.year)
        return HStack(spacing: 10) {
            ForEach(candidates.indices, id: \.self) { index in
                HStack(spacing: 4) {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: 3))
                        path.addLine(to: CGPoint(x: 13, y: 3))
                    }
                    .stroke(styles[index].colour, style: StrokeStyle(lineWidth: 2, dash: styles[index].dash))
                    .frame(width: 13, height: 6)
                    .accessibilityHidden(true)
                    Text(candidates[index].name).lineLimit(1).minimumScaleFactor(0.75)
                }
            }
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .modifier(HomeGlass(radius: 16))
        .accessibilityLabel("Pilotes comparés")
    }

    private var statGlow: Color {
        let colours = seasonColours
        if let season = selectedSeason { return colours[season.year] ?? .gray }
        let palette = careerSeasons.sorted { $0.year < $1.year }.compactMap { colours[$0.year] }
        return HomeCareerColour.gradient(palette, progress: dashboardScrollProgress)
    }

    private func animatedGlow(destination: Color, at date: Date) -> Color {
        guard let glowTransition else { return destination }
        return HomeCareerColour.transition(from: glowTransition.from, to: destination,
                                           began: glowTransition.began, at: date)
    }

    private func metricButton<Content: View>(_ metric: HomeDriverMetric, @ViewBuilder content: () -> Content) -> some View {
        Button {
            HomeHaptics.selection()
            if draft == nil { shownMetric = metric }
        } label: {
            content()
                .contentShape(RoundedRectangle(cornerRadius: 19))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func statCard<Content: View>(_ title: String, icon: String,
                                         minimumHeight: CGFloat = 0, pinsValue: Bool = false,
                                         @ViewBuilder content: () -> Content) -> some View {
        let layout = pinsValue ? AnyLayout(HomeDriverTileValueLayout(minimumHeight: max(0, minimumHeight - 24)))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
        return layout {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 7)
            VStack(alignment: .leading, spacing: 7, content: content)
        }
        .font(.subheadline)
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: minimumHeight, maxHeight: .infinity, alignment: .topLeading)
        .modifier(HomeGlass(radius: 19))
        .background { cardLighting }
        .modifier(HomeDriverProfileScrollBlur(height: resultsFade.height))
    }

    private var cardLighting: some View {
        GeometryReader { geometry in
            let frame = geometry.frame(in: .named(Self.profileSpace))
            if profileSize.width > 0, profileSize.height > 0, frame.width > 0, frame.height > 0 {
                let radius = max(profileSize.width * 1.22, profileSize.height * 0.61)
                let origin = CGPoint(x: 0, y: profileSize.height / 2)
                SwiftUI.TimelineView(.animation(paused: glowTransition == nil)) { timeline in
                    let colour = animatedGlow(destination: statGlow, at: timeline.date)
                    cardLight(colour, at: origin, frame: frame, radius: radius, intensity: 0.38)
                }
                .blur(radius: 8)
                .clipShape(RoundedRectangle(cornerRadius: 19))
            }
        }
        .allowsHitTesting(false)
    }

    private func cardLight(_ colour: Color, at source: CGPoint, frame: CGRect,
                           radius: CGFloat, intensity: Double) -> some View {
        let center = UnitPoint(x: (source.x - frame.minX) / frame.width,
                               y: (source.y - frame.minY) / frame.height)
        return RadialGradient(stops: [
            .init(color: colour.opacity(intensity), location: 0),
            .init(color: colour.opacity(intensity * 0.78), location: 0.28),
            .init(color: colour.opacity(intensity * 0.39), location: 0.58),
            .init(color: colour.opacity(intensity * 0.11), location: 0.84),
            .init(color: .clear, location: 1)
        ], center: center, startRadius: 0, endRadius: radius)
    }

    private func showDriver(_ id: String) {
        guard id != driver.id else { return }
        shownMetric = nil
        openDriver(id)
    }
}

private struct HomeRollingNumber: View {
    let value: Double?
    var step = 1.0
    var alignment: Alignment = .leading
    var format: (Double?) -> String = {
        $0?.formatted(.number.precision(.fractionLength(0...3))) ?? "—"
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var change: Change?

    private struct Change {
        static let duration = 0.55
        let from: Double
        let to: Double
        let began: Date
        let increment: Double

        func value(at date: Date) -> Double {
            let fraction = min(1, max(0, date.timeIntervalSince(began) / Self.duration))
            return from + (to - from) * fraction
        }
    }

    var body: some View {
        ZStack(alignment: alignment) {
            label(value)
            if let change {
                label(change.from)
            }
        }
        .hidden()
        .overlay {
            if let change {
                GeometryReader { geometry in
                    SwiftUI.TimelineView(.animation) { timeline in
                        let exact = change.value(at: timeline.date)
                        let dir = change.to >= change.from ? 1.0 : -1.0
                        let increment = change.increment
                        let distance = abs(exact - change.from) / increment
                        let index = floor(distance)
                        let phase = distance - index
                        let offset = dir * index * increment
                        let current = index == 0 ? change.from : ((change.from + offset) / step).rounded() * step
                        let proposed = current + dir * increment
                        let next = dir > 0 ? min(change.to, proposed) : max(change.to, proposed)
                        let fraction = min(1, phase * increment / max(abs(next - current), step * 0.0001))
                        let travel = geometry.size.height * CGFloat(dir)
                        ZStack(alignment: alignment) {
                            label(current)
                                .offset(y: -travel * CGFloat(fraction))
                            if current != next {
                                label(next)
                                    .offset(y: travel * CGFloat(1 - fraction))
                            }
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: alignment)
                        .clipped()
                    }
                }
            } else {
                label(value)
                    .frame(maxWidth: .infinity, alignment: alignment)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(format(value))
        .onChange(of: value) { old, new in
            guard !reduceMotion, let old, let new, old.isFinite, new.isFinite, step > 0,
                  format(old) != format(new) else { change = nil; return }
            let now = Date.now
            let visible = change?.value(at: now) ?? old
            let from = (visible / step).rounded() * step
            // Keep large deltas readable within the same duration by rolling through evenly spaced values.
            let units = abs(new - from) / step
            let increment = max(1, ceil(units / 12)) * step
            change = Change(from: from, to: new, began: now, increment: increment)
        }
        .task(id: change?.began) {
            guard let began = change?.began else { return }
            do { try await Task.sleep(for: .seconds(Change.duration)) } catch { return }
            if change?.began == began { change = nil }
        }
    }

    private func label(_ number: Double?) -> some View {
        Text(verbatim: format(number))
            .lineLimit(1)
            .minimumScaleFactor(0.45)
    }
}

private struct HomeDriverVersusValuesLayout: Layout {
    private let gap: CGFloat = 6

    private func columns(for width: CGFloat, subviews: Subviews) -> (left: CGFloat, right: CGFloat) {
        let available = max(0, width - gap)
        let preferredLeft = subviews[0].sizeThatFits(.unspecified).width
        let preferredRight = subviews[1].sizeThatFits(.unspecified).width
        let remaining = available - preferredLeft
        let right = min(preferredRight, max(available * 0.48, remaining))
        return (available - right, right)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width ?? (subviews[0].sizeThatFits(.unspecified).width
            + gap + subviews[1].sizeThatFits(.unspecified).width)
        let columns = columns(for: width, subviews: subviews)
        let left = subviews[0].sizeThatFits(ProposedViewSize(width: columns.left, height: proposal.height))
        let right = subviews[1].sizeThatFits(ProposedViewSize(width: columns.right, height: proposal.height))
        return CGSize(width: width, height: max(left.height, right.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let columns = columns(for: bounds.width, subviews: subviews)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading,
                          proposal: ProposedViewSize(width: columns.left, height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.maxY), anchor: .bottomTrailing,
                          proposal: ProposedViewSize(width: columns.right, height: bounds.height))
    }
}

private struct HomeDriverTileValueLayout: Layout {
    let minimumHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        return CGSize(width: proposal.width ?? sizes.map(\.width).max() ?? 0,
                      height: max(minimumHeight, sizes.map(\.height).reduce(0, +)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = ProposedViewSize(width: bounds.width, height: nil)
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: column)
        if subviews.count > 1 {
            subviews.last?.place(at: CGPoint(x: bounds.minX, y: bounds.maxY),
                                 anchor: .bottomLeading, proposal: column)
        }
    }
}

private struct HomeDriverDuelRow: View {
    let duel: HomeDriverSportingHistory.Duel
    let openDriver: (String) -> Void
    var linksEnabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if linksEnabled {
                Button { openDriver(duel.id) } label: {
                    Text(verbatim: duel.name).font(.subheadline)
                }
                .buttonStyle(.plain)
            } else {
                Text(verbatim: duel.name).font(.subheadline)
            }
            LabeledContent("Qualifications") { score(duel.qualifying) }
            LabeledContent("Courses") { score(duel.race) }
        }
    }

    @ViewBuilder
    private func score(_ score: HomeDriverSportingHistory.Score) -> some View {
        if score.ahead + score.behind + score.tied == 0 {
            Text("—")
        } else {
            HStack(spacing: 4) {
                HomeRollingNumber(value: Double(score.ahead), alignment: .trailing).fontWeight(.bold)
                    .foregroundStyle(score.ahead > score.behind ? Color.red : Color.primary)
                Text("–")
                HomeRollingNumber(value: Double(score.behind))
                    .foregroundStyle(score.behind > score.ahead ? Color.red : Color.primary)
                if score.tied > 0 {
                    Text("· \(score.tied) égal.").foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            .accessibilityLabel("Pilote sélectionné \(score.ahead), coéquipier \(score.behind), égalités \(score.tied)")
        }
    }
}

private typealias HomePanelDrag = AnyGesture<DragGesture.Value>

private struct HomeDriverMetricSheet<Content: View>: View {
    let close: () -> Void
    @ViewBuilder let content: (HomePanelDrag, HomePanelDrag, Binding<Bool>, @escaping () -> Void) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appBottomMenuBottomSpace) private var menuBottomSpace
    @State private var expanded = false
    @State private var offset: CGFloat = 0
    @State private var atTop = true
    @State private var dragging: Bool?
    @State private var entered = false
    @State private var closing = false

    var body: some View {
        GeometryReader { geometry in
            let full = geometry.size.height
            let half = full * 0.5
            let height = expanded ? full : half
            let visibleHeight = max(1, min(full, height - offset))
            let expansion = min(1, max(0, (visibleHeight - half) / max(1, half)))
            let dragOffset = max(0, offset - height + 1)
            let exitDistance = visibleHeight + max(geometry.safeAreaInsets.bottom, menuBottomSpace) + 48
            let panelY = entered ? dragOffset : max(dragOffset, exitDistance)
            let headerDrag = drag(full: full, fromScroll: false)
            let scrollDrag = drag(full: full, fromScroll: true)
            ZStack(alignment: .bottom) {
                Color.black.opacity(entered ? 0.42 - 0.30 * expansion : 0)
                    .ignoresSafeArea()
                    .onTapGesture { dismiss() }
                    .accessibilityHidden(true)

                VStack(spacing: 0) {
                    Capsule()
                        .fill(.secondary.opacity(0.6))
                        .frame(width: 36, height: 5)
                        .frame(maxWidth: .infinity)
                        .frame(height: 16)
                        .contentShape(Rectangle())
                        .gesture(headerDrag)
                        .accessibilityHidden(true)
                    content(headerDrag, scrollDrag, $atTop, { dismiss() })
                        .safeAreaPadding(.bottom, max(4, menuBottomSpace))
                }
                .frame(maxWidth: .infinity)
                .frame(height: visibleHeight, alignment: .top)
                .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                // Keep the same glass surface attached to the panel at either height.
                .modifier(HomeGlass(radius: 30))
                .offset(y: panelY)
                .accessibilityAction(.escape) { dismiss() }
                .accessibilityAction(named: Text(expanded ? "Réduire" : "Agrandir")) {
                    withAnimation(animation) { expanded.toggle() }
                }
                .accessibilityAction(named: Text("Fermer")) { dismiss() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(entered && !closing)
        .task {
            if !reduceMotion {
                do { try await Task.sleep(for: .milliseconds(20)) }
                catch { return }
            }
            guard !Task.isCancelled, !entered, !closing else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.30)) { entered = true }
        }
    }

    private var animation: Animation? {
        reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.88)
    }

    private func dismiss() {
        guard !closing else { return }
        guard !reduceMotion else { close(); return }
        closing = true
        withAnimation(.easeIn(duration: 0.26), completionCriteria: .logicallyComplete) {
            entered = false
        } completion: {
            close()
        }
    }

    private func drag(full: CGFloat, fromScroll: Bool) -> HomePanelDrag {
        AnyGesture(DragGesture(minimumDistance: 8, coordinateSpace: .global).onChanged { value in
            if dragging == nil {
                let y = value.translation.height
                guard abs(y) > abs(value.translation.width) else { return }
                dragging = !fromScroll || (expanded && atTop && y > 0)
            }
            if dragging == true { offset = value.translation.height }
        }.onEnded { value in
            defer { dragging = nil }
            guard dragging == true else { return }
            let rest = expanded ? full : full * 0.5
            let momentum = value.predictedEndTranslation.height - value.translation.height
            let releaseHeight = min(full, max(0, rest - value.translation.height))
            let landing = releaseHeight - momentum
            if landing < full * 0.25 {
                dismiss()
                return
            }
            withAnimation(animation) {
                offset = 0
                expanded = landing > full * 0.75
            }
        })
    }
}

private struct HomeDriverMetricDetail: View {
    let metric: HomeDriverMetric
    let driver: HomeDriverArchive.Driver
    let archive: HomeDriverArchive
    let season: HomeDriverArchive.Season?
    let circuit: HomeDriverSportingHistory.Circuit?
    let duels: [HomeDriverSportingHistory.Duel]

    let panelDrag: HomePanelDrag
    let scrollDrag: HomePanelDrag
    @Binding var atTop: Bool
    let openDriver: (String) -> Void

    @State private var rows: [HomeDriverSportingHistory.RankedDriver]?

    var body: some View {
        if metric == .rank {
            HomeDriverChampionshipDetail(driver: driver, archive: archive, season: season,
                                         panelDrag: panelDrag, scrollDrag: scrollDrag, atTop: $atTop, openDriver: openDriver)
        } else {
            metricDetail
        }
    }

    private var metricDetail: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: metric.displayTitle).font(.headline)
                Text(verbatim: metric.explanation)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let circuit, metric == .circuit {
                    Text(verbatim: circuit.name).font(.headline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .contentShape(Rectangle())
            .gesture(panelDrag)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if metric == .duels {
                        Text("Toutes les saisons communes").font(.headline)
                        ForEach(duels) { duel in
                            HomeDriverDuelRow(duel: duel, openDriver: openDriver)
                            Divider()
                        }
                    } else {
                        rankingContent
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y <= -geometry.contentInsets.top + 1
            } action: { _, top in
                atTop = top
            }
            .simultaneousGesture(scrollDrag)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            guard metric != .duels, rows == nil else { return }
            let results = await HomeDriverSportingHistory.ranking(metric, archive: archive, circuit: circuit?.id)
            if !Task.isCancelled { rows = results }
        }
    }

    @ViewBuilder
    private var rankingContent: some View {
        Text("Classement historique").font(.headline)
        if let rows {
            if rows.isEmpty {
                Text("Données comparables indisponibles.").foregroundStyle(.secondary)
            } else {
                if let own = rows.first(where: { $0.id == driver.id }) {
                    LabeledContent("Rang de \(driver.name)", value: "\(own.rank) / \(rows.count)")
                } else {
                    Text("Pas de rang pour \(driver.name).").foregroundStyle(.secondary)
                }
                HStack {
                    Text("Rang").frame(width: 39, alignment: .leading)
                    Text("Pilote")
                    Spacer()
                    Text(metric == .circuit ? "V · P · Pts" : "Valeur")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                ForEach(rows) { row in
                    HStack {
                        rankLabel(row.rank)
                            .frame(width: 39, alignment: .leading)
                        driverName(row.name, id: row.id)
                        Spacer(minLength: 6)
                        Text(verbatim: row.display).monospacedDigit()
                    }
                    .font(.subheadline)
                    .padding(.vertical, 4)
                    Divider()
                }
            }
        } else {
            ProgressView()
        }
    }

    private func driverName(_ name: String, id: String) -> some View {
        Button { openDriver(id) } label: {
            Text(verbatim: name).fontWeight(id == driver.id ? .bold : .regular)
        }
        .buttonStyle(.plain)
        .disabled(id == driver.id)
    }

    @ViewBuilder
    private func rankLabel(_ rank: Int) -> some View {
        if (1...3).contains(rank) {
            let colour: Color = rank == 1 ? .yellow : rank == 2 ? Color(white: 0.80)
                : Color(red: 0.85, green: 0.55, blue: 0.32)
            Image(systemName: "trophy.fill")
                .foregroundStyle(colour)
                .accessibilityLabel("Rang \(rank)")
        } else {
            Text(rank.formatted()).monospacedDigit()
        }
    }
}

private struct HomeDriverChampionshipDetail: View {
    let driver: HomeDriverArchive.Driver
    let archive: HomeDriverArchive
    let season: HomeDriverArchive.Season?
    let panelDrag: HomePanelDrag
    let scrollDrag: HomePanelDrag
    @Binding var atTop: Bool
    let openDriver: (String) -> Void

    @State private var results: [Result] = []
    @State private var availablePositions: [Int] = []
    @State private var position = 1
    @State private var fourthPosition = 4

    private struct Result: Identifiable {
        let driverID: String
        let name: String
        let counts: [Int: Int]
        var id: String { driverID }

        func count(at rank: Int) -> Int { counts[rank, default: 0] }
    }

    private var columns: [Int] { [1, 2, 3, fourthPosition] }

    var body: some View {
        let rows = results.filter { $0.count(at: position) > 0 }.sorted { lhs, rhs in
            let left = lhs.count(at: position), right = rhs.count(at: position)
            if left != right { return left > right }
            return (lhs.name, lhs.id) < (rhs.name, rhs.id)
        }
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Classement du championnat").font(.headline)
                Text("Nombre de saisons terminées à chaque position")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
            .contentShape(Rectangle())
            .gesture(panelDrag)

            GeometryReader { geometry in
                let columnWidth = floor(geometry.size.width * 0.155)
                VStack(spacing: 4) {
                    HStack(spacing: 0) {
                        Text("Pilote")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(1...3, id: \.self) { rank in
                            Button {
                                select(rank)
                            } label: {
                                positionLabel(rank)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(position == rank ? .isSelected : [])
                            .frame(width: columnWidth)
                        }
                        fourthColumn.frame(width: columnWidth)
                    }

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(rows) { result in
                                resultRow(result, columnWidth: columnWidth)
                                Divider()
                            }
                            if rows.isEmpty {
                                Text("Aucun pilote à cette position.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.bottom, 8)
                    }
                    .id(position)
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        geometry.contentOffset.y <= -geometry.contentInsets.top + 1
                    } action: { _, top in
                        atTop = top
                    }
                    .simultaneousGesture(scrollDrag)
                }
            }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { loadStandings() }
    }

    private func resultRow(_ result: Result, columnWidth: CGFloat) -> some View {
        return HStack(spacing: 0) {
            driverName(result.name, id: result.id)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(columns, id: \.self) { rank in
                let count = result.count(at: rank)
                Text(count.formatted())
                    .monospacedDigit()
                    .foregroundStyle(count == 0 ? Color.secondary : Color.primary)
                    .frame(width: columnWidth)
                    .accessibilityLabel("P\(rank), \(count) saisons")
            }
        }
        .font(.subheadline)
        .padding(.vertical, 6)
    }

    private func driverName(_ name: String, id: String) -> some View {
        Button { openDriver(id) } label: {
            Text(verbatim: name).fontWeight(id == driver.id ? .bold : .regular)
        }
        .buttonStyle(.plain)
        .disabled(id == driver.id)
    }

    @ViewBuilder
    private var fourthColumn: some View {
        if position == fourthPosition {
            Menu {
                ForEach(availablePositions.filter { $0 >= 4 }, id: \.self) { rank in
                    Button {
                        fourthPosition = rank
                        select(rank)
                    } label: {
                        if rank == fourthPosition { Label("P\(rank)", systemImage: "checkmark") }
                        else { Text("P\(rank)") }
                    }
                }
            } label: {
                positionLabel(fourthPosition)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Changer la quatrième position affichée")
            .accessibilityAddTraits(.isSelected)
        } else {
            Button { select(fourthPosition) } label: {
                positionLabel(fourthPosition)
            }
            .buttonStyle(.plain)
        }
    }

    private func positionLabel(_ rank: Int) -> some View {
        HStack(spacing: 3) {
            Text("P\(rank)").monospacedDigit().fontWeight(.semibold)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .opacity(position == rank ? 1 : 0)
                .accessibilityHidden(true)
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(positionBackground(rank), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(RoundedRectangle(cornerRadius: 12))
    }

    private func positionBackground(_ rank: Int) -> Color {
        .white.opacity(position == rank ? 0.15 : 0.05)
    }

    private func select(_ rank: Int) {
        guard rank != position else { return }
        HomeHaptics.selection()
        atTop = true
        position = rank
    }

    private func loadStandings() {
        guard results.isEmpty else { return }
        var ranks = Set<Int>()
        // Current-year standings may still be provisional in the bundled archive.
        let currentYear = Calendar.current.component(.year, from: .now)
        results = archive.drivers.compactMap { driver in
            var counts: [Int: Int] = [:]
            for season in driver.seasons where season.totalRaceStarts > 0 && season.year < currentYear {
                guard let rank = championshipPosition(season) else { continue }
                counts[rank, default: 0] += 1
            }
            guard !counts.isEmpty else { return nil }
            ranks.formUnion(counts.keys)
            return Result(driverID: driver.id, name: driver.name, counts: counts)
        }
        availablePositions = ranks.sorted()
        let initial = season.flatMap(championshipPosition) ?? driver.bestChampionshipPosition ?? 1
        if initial >= 4 { fourthPosition = initial }
        position = initial
    }

    private func championshipPosition(_ season: HomeDriverArchive.Season) -> Int? {
        guard let text = season.positionText, let rank = Int(text), rank > 0 else { return nil }
        return rank
    }
}

nonisolated private enum HomeDriverMetric: String, Identifiable, CaseIterable, Sendable {
    case titles = "Titres mondiaux"
    case seasons = "Saisons disputées"
    case rank = "Classement"
    case standings = "Points au championnat"
    case starts = "Départs"
    case wins = "Victoires"
    case podiums = "Podiums"
    case poles = "Poles"
    case fastest = "Meilleurs tours"
    case slams = "Grands chelems"
    case points = "Points marqués"
    case modern = "Points · barème 2026"
    case winRate = "Taux de victoire"
    case podiumRate = "Taux de podium"
    case poleRate = "Taux de pole"
    case pointsRate = "Points par départ"
    case laps = "Tours parcourus"
    case sprints = "Départs en sprint"
    case sprintWins = "Victoires en sprint"
    case driverOfDay = "Pilote du jour"
    case retirements = "Abandons"
    case scoringFinishes = "Arrivées dans les points"
    case averageGrid = "Grille moyenne"
    case averageFinish = "Arrivée moyenne"
    case gains = "Places gagnées"
    case finishRate = "Taux d’arrivée classée"
    case scoringRate = "Taux d’arrivées dans les points"
    case poleConversion = "Victoires depuis la pole"
    case circuit = "Meilleur circuit"
    case duels = "Face aux coéquipiers"

    var id: String { rawValue }
    var displayTitle: String { self == .duels ? "Face à face" : rawValue }

    var icon: String {
        switch self {
        case .titles, .wins, .winRate: "trophy"
        case .rank, .podiums, .podiumRate: "medal"
        case .poles, .poleRate: "timer"
        case .fastest: "stopwatch"
        case .points, .pointsRate, .standings: "chart.bar"
        case .modern: "sum"
        case .seasons: "calendar"
        case .slams: "star"
        case .sprints, .sprintWins: "bolt"
        case .driverOfDay: "hand.thumbsup"
        case .retirements: "exclamationmark.circle"
        case .scoringFinishes: "checkmark.circle"
        case .averageGrid, .gains: "arrow.up.right"
        case .duels: "person.2"
        default: "flag.checkered"
        }
    }

    var ascending: Bool { [.rank, .averageGrid, .averageFinish].contains(self) }

    var highlightsVersusBest: Bool {
        switch self {
        case .seasons, .starts, .laps, .sprints, .retirements: return false
        default: return true
        }
    }

    var needsResults: Bool {
        [.retirements, .scoringFinishes, .averageGrid, .averageFinish, .gains, .circuit,
         .finishRate, .scoringRate, .poleConversion].contains(self)
    }

    var explanation: String {
        switch self {
        case .titles: "Nombre de championnats du monde des pilotes remportés. En vue annuelle, le total va jusqu’à la fin de la saison affichée."
        case .seasons: "Saisons avec au moins un départ en Grand Prix. En vue annuelle, le total s’arrête à la saison affichée."
        case .rank: "Meilleure position au classement des pilotes sur l’ensemble de la carrière. La carte annuelle affiche le classement de la saison."
        case .standings: "Points officiellement retenus au championnat, y compris les règles historiques de décompte."
        case .starts: "Grands Prix dont le pilote a pris le départ."
        case .wins: "Courses de Grand Prix remportées."
        case .podiums: "Courses de Grand Prix terminées dans les trois premières positions."
        case .poles: "Poles enregistrées dans les archives de Formule 1."
        case .fastest: "Meilleurs tours officiels réalisés en course."
        case .slams: "Grands Prix où le pilote a signé la pole et le meilleur tour, gagné et mené chaque tour."
        case .points: "Points marqués au barème de l’époque, sprints compris. Les barèmes varient selon les saisons."
        case .modern: "Résultats historiques recalculés avec le barème 2026."
        case .winRate: "Victoires divisées par le nombre de départs en Grand Prix."
        case .podiumRate: "Podiums divisés par le nombre de départs en Grand Prix."
        case .poleRate: "Poles divisées par le nombre de départs en Grand Prix."
        case .pointsRate: "Points marqués au barème de l’époque, sprints compris, divisés par les départs en Grand Prix."
        case .laps: "Tours parcourus en course d’après les résultats archivés."
        case .sprints: "Sprints dont le pilote a pris le départ."
        case .sprintWins: "Sprints remportés."
        case .driverOfDay: "Distinctions de pilote du jour recensées dans les archives."
        case .retirements: "Départs suivis d’un abandon documenté dans les résultats de course. Le classement commence par le plus grand nombre."
        case .scoringFinishes: "Courses terminées et classées avec au moins une fraction de point marquée en course."
        case .averageGrid: "Moyenne des positions de départ renseignées. La position moyenne la plus basse est classée première."
        case .averageFinish: "Moyenne des positions d’arrivée classées. La position moyenne la plus basse est classée première."
        case .gains: "Somme des places gagnées ou perdues entre la grille et l’arrivée, lorsque ces deux positions sont renseignées."
        case .finishRate: "Arrivées classées divisées par le nombre de départs renseignés."
        case .scoringRate: "Arrivées classées avec des points en course, divisées par les départs renseignés."
        case .poleConversion: "Nombre de courses remportées après avoir pris le départ en première position."
        case .circuit: "Meilleur circuit du pilote par victoires, puis podiums et points. Le tableau compare les pilotes sur ce circuit, toutes saisons confondues."
        case .duels: "Comparaison directe avec chaque coéquipier, toutes saisons communes confondues. Le score compte les manches où les deux pilotes sont classés. Le nombre en rouge indique qui a terminé devant le plus souvent."
        }
    }

    func value(_ driver: HomeDriverArchive.Driver, season: HomeDriverArchive.Season? = nil) -> Double? {
        let starts = Double(season?.totalRaceStarts ?? driver.totalRaceStarts)
        let wins = Double(season?.totalRaceWins ?? driver.totalRaceWins)
        let podiums = Double(season?.totalPodiums ?? driver.totalPodiums)
        let poles = Double(season?.totalPolePositions ?? driver.totalPolePositions)
        let points = season?.totalPoints ?? driver.totalPoints
        switch self {
        case .titles, .seasons: return value(driver, through: season?.year)
        case .rank:
            if let season { return season.positionText.flatMap { Double($0) } }
            return driver.bestChampionshipPosition.map { Double($0) }
        case .standings: return season == nil ? driver.totalChampionshipPoints : season?.championshipPoints
        case .starts: return starts
        case .wins: return wins
        case .podiums: return podiums
        case .poles: return poles
        case .fastest: return Double(season?.totalFastestLaps ?? driver.totalFastestLaps)
        case .slams: return Double(season?.totalGrandSlams ?? driver.totalGrandSlams)
        case .points: return points
        case .modern: return season?.modernPoints ?? driver.modernPoints
        case .winRate: return starts > 0 ? wins / starts : nil
        case .podiumRate: return starts > 0 ? podiums / starts : nil
        case .poleRate: return starts > 0 ? poles / starts : nil
        case .pointsRate: return starts > 0 ? points / starts : nil
        case .laps: return Double(season?.totalRaceLaps ?? driver.totalRaceLaps)
        case .sprints: return Double(season?.totalSprintRaceStarts ?? driver.totalSprintRaceStarts)
        case .sprintWins: return Double(season?.totalSprintRaceWins ?? driver.totalSprintRaceWins)
        case .driverOfDay: return Double(season?.totalDriverOfTheDay ?? driver.totalDriverOfTheDay)
        default: return nil
        }
    }

    var isCareerCumulative: Bool { self == .titles || self == .seasons }

    func value(_ driver: HomeDriverArchive.Driver, through year: Int?) -> Double {
        if self == .titles, year == nil { return Double(driver.totalChampionshipWins) }
        return Double(driver.seasons.filter { season in
            (year.map { season.year <= $0 } ?? true)
                && (self == .titles ? season.championshipWon : season.totalRaceStarts > 0)
        }.count)
    }

    func value(_ driver: HomeDriverArchive.Driver, years: Set<Int>) -> Double? {
        let seasons = driver.seasons.filter { years.contains($0.year) && $0.totalRaceStarts > 0 }
        guard !seasons.isEmpty else { return nil }
        switch self {
        case .seasons:
            return Double(seasons.count)
        case .titles:
            return Double(seasons.filter(\.championshipWon).count)
        case .rank:
            return seasons.compactMap { value(driver, season: $0) }.min()
        case .winRate, .podiumRate, .poleRate, .pointsRate:
            let counts: HomeDriverMetric
            switch self {
            case .winRate: counts = .wins
            case .podiumRate: counts = .podiums
            case .poleRate: counts = .poles
            default: counts = .points
            }
            let total = seasons.compactMap { counts.value(driver, season: $0) }.reduce(0, +)
            let starts = seasons.reduce(0) { $0 + $1.totalRaceStarts }
            return total / Double(starts)
        default:
            let values = seasons.compactMap { value(driver, season: $0) }
            return values.isEmpty ? nil : values.reduce(0, +)
        }
    }

    var rollingStep: Double {
        switch self {
        case .winRate, .podiumRate, .poleRate, .finishRate, .scoringRate: return 0.001
        case .averageGrid, .averageFinish: return 0.1
        case .points, .standings, .modern, .pointsRate: return 0.01
        default: return 1
        }
    }

    func formatted(_ value: Double?) -> String {
        guard let value else { return "—" }
        switch self {
        case .rank: return "P\(Int(value))"
        case .winRate, .podiumRate, .poleRate, .finishRate, .scoringRate:
            return value.formatted(.percent.precision(.fractionLength(0...1)))
        case .gains: return value.formatted(.number.sign(strategy: .always()))
        case .averageGrid, .averageFinish:
            return value.formatted(.number.precision(.fractionLength(0...1)))
        case .circuit: return value.formatted(.number.precision(.fractionLength(0...2)))
        default: return value.formatted(.number.precision(.fractionLength(0...2)))
        }
    }
}

nonisolated private struct HomeDriverSportingHistory: Sendable {
    private typealias Result = HomeDriverArchive.Participation.Result

    struct Score: Sendable {
        var ahead = 0
        var behind = 0
        var tied = 0

        mutating func compare(_ driver: Int, _ teammate: Int) {
            if driver < teammate { ahead += 1 }
            else if driver > teammate { behind += 1 }
            else { tied += 1 }
        }
    }

    struct Duel: Identifiable, Sendable {
        let id: String
        let name: String
        var qualifying = Score()
        var race = Score()
        var firstMeeting: String
    }

    struct Circuit: Sendable {
        let id: String
        let name: String
        var starts = 0
        var wins = 0
        var podiums = 0
        var points = 0.0
    }

    struct Summary: Sendable {
        let bestCircuit: Circuit?
        let retirements: Int
        let pointsFinishes: Int
        let averageGrid: String
        let averageFinish: String
        let placesGained: String
        let duels: [Duel]
    }

    private struct Race: Sendable {
        let event: HomeDriverArchive.GrandPrix
        let finish: Int?
        let grid: Int?
        let retired: Bool
        let racePoints: Double
        let weekendPoints: Double
    }

    private struct Comparison: Sendable {
        let year: Int
        let date: String
        let teammateID: String
        let name: String
        let qualifying: Bool
        let driver: Int?
        let teammate: Int?
    }

    private let races: [Race]
    private let comparisons: [Comparison]

    private static func raceRecords(_ entries: [HomeDriverArchive.Participation],
                                    events: [Int: HomeDriverArchive.GrandPrix]) -> [Race] {
        entries.compactMap { entry -> Race? in
            guard let event = events[entry.raceId] else { return nil }
            let rows = (entry.sessions[.race] ?? []).filter(isStart)
            guard !rows.isEmpty else { return nil }
            let finish = rows.compactMap(classifiedRank).min()
            let grid = entry.sessions[.grid]?.compactMap(\.positionNumber).filter { $0 > 0 }.min()
            let racePoints = rows.reduce(0) { $0 + ($1.points ?? 0) }
            let sprintPoints = (entry.sessions[.sprint] ?? []).reduce(0) { $0 + ($1.points ?? 0) }
            return Race(event: event, finish: finish, grid: grid,
                        retired: finish == nil && rows.contains { $0.reasonRetired != nil || $0.positionText == "DNF" },
                        racePoints: racePoints, weekendPoints: racePoints + sprintPoints)
        }
    }

    struct RankedDriver: Identifiable, Sendable {
        let id: String
        let name: String
        let rank: Int
        let display: String
    }

    @concurrent static func ranking(_ metric: HomeDriverMetric, archive: HomeDriverArchive,
                                    circuit: String?) async -> [RankedDriver] {
        let events = Dictionary(uniqueKeysWithValues: archive.events.map { ($0.id, $0) })
        var candidates: [(driver: HomeDriverArchive.Driver, values: [Double], display: String)] = []
        for driver in archive.drivers where driver.totalRaceStarts > 0 {
            if Task.isCancelled { return [] }
            if metric.needsResults {
                guard let entries = try? await HomeDriverArchive.participations(for: driver) else { continue }
                let races = raceRecords(entries, events: events)
                if metric == .circuit {
                    let relevant = races.filter { ($0.event.circuitId ?? $0.event.name) == circuit }
                    guard !relevant.isEmpty else { continue }
                    let wins = relevant.filter { $0.finish == 1 }.count
                    let podiums = relevant.filter { ($0.finish ?? Int.max) <= 3 }.count
                    let points = relevant.reduce(0) { $0 + $1.weekendPoints }
                    let label = "\(wins) · \(podiums) · \(metric.formatted(points))"
                    candidates.append((driver, [Double(wins), Double(podiums), points], label))
                } else if let value = resultMetric(metric, races: races) {
                    candidates.append((driver, [value], metric.formatted(value)))
                }
            } else if let value = metric.value(driver) {
                candidates.append((driver, [value], metric.formatted(value)))
            }
        }
        if metric != .gains {
            let positive = candidates.filter { $0.values.contains(where: { $0 > 0 }) }
            if !positive.isEmpty { candidates = positive }
        }
        candidates.sort { lhs, rhs in
            if lhs.values != rhs.values {
                return metric.ascending ? lhs.values.lexicographicallyPrecedes(rhs.values)
                    : rhs.values.lexicographicallyPrecedes(lhs.values)
            }
            return (lhs.driver.name, lhs.driver.id) < (rhs.driver.name, rhs.driver.id)
        }
        var rank = 0
        return candidates.enumerated().map { index, row in
            if index == 0 || candidates[index - 1].values != row.values { rank = index + 1 }
            return RankedDriver(id: row.driver.id, name: row.driver.name, rank: rank, display: row.display)
        }
    }

    private static func resultMetric(_ metric: HomeDriverMetric, races: [Race]) -> Double? {
        guard !races.isEmpty else { return nil }
        switch metric {
        case .retirements: return Double(races.filter(\.retired).count)
        case .scoringFinishes: return Double(races.filter { $0.finish != nil && $0.racePoints > 0 }.count)
        case .averageGrid: return mean(races.compactMap(\.grid))
        case .averageFinish: return mean(races.compactMap(\.finish))
        case .finishRate: return Double(races.filter { $0.finish != nil }.count) / Double(races.count)
        case .scoringRate: return Double(races.filter { $0.finish != nil && $0.racePoints > 0 }.count) / Double(races.count)
        case .poleConversion: return Double(races.filter { $0.grid == 1 && $0.finish == 1 }.count)
        case .gains:
            let gains = races.compactMap { race -> Int? in
                guard let grid = race.grid, let finish = race.finish else { return nil }
                return grid - finish
            }
            return gains.isEmpty ? nil : Double(gains.reduce(0, +))
        default: return nil
        }
    }

    private static func mean(_ values: [Int]) -> Double? {
        values.isEmpty ? nil : Double(values.reduce(0, +)) / Double(values.count)
    }

    @concurrent static func resultsOnly(driver: HomeDriverArchive.Driver, archive: HomeDriverArchive) async -> Self {
        let entries = (try? await HomeDriverArchive.participations(for: driver)) ?? []
        let events = Dictionary(uniqueKeysWithValues: archive.events.map { ($0.id, $0) })
        return Self(races: raceRecords(entries, events: events), comparisons: [])
    }

    @concurrent static func build(driver: HomeDriverArchive.Driver, archive: HomeDriverArchive,
                                  entries: [HomeDriverArchive.Participation]) async -> Self {
        let events = Dictionary(uniqueKeysWithValues: archive.events.map { ($0.id, $0) })
        let own = Dictionary(uniqueKeysWithValues: entries.map { ($0.raceId, $0) })
        let teamsByYear = Dictionary(uniqueKeysWithValues: driver.seasons.map { ($0.year, Set($0.constructors)) })
        let races = raceRecords(entries, events: events)
        var comparisons: [Comparison] = []
        for teammate in archive.drivers where teammate.id != driver.id {
            if Task.isCancelled { break }
            let sharedYears = Set(teammate.seasons.compactMap { season -> Int? in
                guard let teams = teamsByYear[season.year], !teams.isDisjoint(with: season.constructors) else { return nil }
                return season.year
            })
            guard !sharedYears.isEmpty,
                  let entries = try? await HomeDriverArchive.participations(for: teammate) else { continue }
            for entry in entries {
                guard let event = events[entry.raceId], sharedYears.contains(event.year),
                      let driverEntry = own[entry.raceId] else { continue }
                for session in [HomeDriverArchive.Participation.Session.qualifying, .race] {
                    for left in driverEntry.sessions[session] ?? [] {
                        guard let team = left.constructorId,
                              let right = entry.sessions[session]?.first(where: { isTeammate(left, $0, team: team) })
                        else { continue }
                        comparisons.append(Comparison(year: event.year, date: event.date, teammateID: teammate.id,
                                                      name: teammate.name, qualifying: session == .qualifying,
                                                      driver: classifiedRank(left), teammate: classifiedRank(right)))
                        break
                    }
                }
            }
        }
        return Self(races: races, comparisons: comparisons)
    }

    static func isStart(_ row: HomeDriverArchive.Participation.Result) -> Bool {
        guard let code = row.positionText else { return (row.laps ?? 0) > 0 }
        return !["DNS", "DNQ", "DNPQ", "DNA", "WD", "EX", "EXC"].contains(code) || (row.laps ?? 0) > 0
    }

    private static func classifiedRank(_ row: Result) -> Int? {
        guard let text = row.positionText, let rank = Int(text), rank > 0 else { return nil }
        return row.positionNumber ?? rank
    }

    static func versusRank(_ entry: HomeDriverArchive.Participation?, session: HomeDriverArchive.Participation.Session) -> Int? {
        (entry?.sessions[session] ?? []).compactMap(classifiedRank).min()
    }

    private static func isTeammate(_ lhs: Result, _ rhs: Result, team: String) -> Bool {
        guard rhs.constructorId == team else { return false }
        if lhs.sharedCar == true, let number = lhs.driverNumber, number == rhs.driverNumber { return false }
        guard let lhsEntrants = lhs.entrantIds, !lhsEntrants.isEmpty,
              let rhsEntrants = rhs.entrantIds, !rhsEntrants.isEmpty else { return true }
        return !Set(lhsEntrants).isDisjoint(with: rhsEntrants)
    }

    private func circuitRecords(years: Set<Int>?) -> [String: Circuit] {
        var circuits: [String: Circuit] = [:]
        for race in races where years?.contains(race.event.year) ?? true {
            let circuit = race.event.circuitId
            let key = circuit ?? race.event.name
            let name = circuit?.replacingOccurrences(of: "-", with: " ").capitalized ?? race.event.name
            var record = circuits[key, default: Circuit(id: key, name: name)]
            record.starts += 1
            if race.finish == 1 { record.wins += 1 }
            if let finish = race.finish, finish <= 3 { record.podiums += 1 }
            record.points += race.weekendPoints
            circuits[key] = record
        }
        return circuits
    }

    func circuitRecord(_ id: String, years: Set<Int>?) -> Circuit? {
        circuitRecords(years: years)[id]
    }

    func bestCircuit(years: Set<Int>?) -> Circuit? {
        let best = circuitRecords(years: years).values.sorted {
            if $0.wins != $1.wins { return $0.wins > $1.wins }
            if $0.podiums != $1.podiums { return $0.podiums > $1.podiums }
            if $0.points != $1.points { return $0.points > $1.points }
            return $0.name < $1.name
        }.first
        return best.flatMap { $0.wins > 0 || $0.podiums > 0 || $0.points > 0 ? $0 : nil }
    }

    func summary(year: Int?) -> Summary {
        let selected = races.filter { year == nil || $0.event.year == year }
        var duels: [String: Duel] = [:]
        for comparison in comparisons where year == nil || comparison.year == year {
            let id = comparison.teammateID
            var duel = duels[id, default: Duel(id: id, name: comparison.name, firstMeeting: comparison.date)]
            duel.firstMeeting = min(duel.firstMeeting, comparison.date)
            if let own = comparison.driver, let other = comparison.teammate {
                if comparison.qualifying { duel.qualifying.compare(own, other) }
                else { duel.race.compare(own, other) }
            }
            duels[id] = duel
        }
        let gains = selected.compactMap { race -> Int? in
            guard let grid = race.grid, let finish = race.finish else { return nil }
            return grid - finish
        }
        return Summary(bestCircuit: bestCircuit(years: year.map { Set([$0]) }),
                       retirements: selected.filter(\.retired).count,
                       pointsFinishes: selected.filter { $0.finish != nil && $0.racePoints > 0 }.count,
                       averageGrid: Self.average(selected.compactMap(\.grid)),
                       averageFinish: Self.average(selected.compactMap(\.finish)),
                       placesGained: gains.isEmpty ? "—" : gains.reduce(0, +).formatted(.number.sign(strategy: .always())),
                       duels: duels.values.sorted {
                           ($0.firstMeeting, $0.name) < ($1.firstMeeting, $1.name)
                       })
    }

    func numeric(_ metric: HomeDriverMetric, year: Int?) -> Double? {
        numeric(metric, years: year.map { Set([$0]) })
    }

    func numeric(_ metric: HomeDriverMetric, years: Set<Int>?) -> Double? {
        let selected = years.map { years in races.filter { years.contains($0.event.year) } } ?? races
        return Self.resultMetric(metric, races: selected)
    }

    private static func average(_ values: [Int]) -> String {
        guard !values.isEmpty else { return "—" }
        return (Double(values.reduce(0, +)) / Double(values.count))
            .formatted(.number.precision(.fractionLength(0...1)))
    }
}

private extension HomeDriverArchive.GrandPrix {
    nonisolated var flag: String? {
        let region: String?
        switch grandPrixId {
        case "70th-anniversary", "great-britain": region = "GB"
        case "abu-dhabi": region = "AE"
        case "argentina": region = "AR"
        case "australia": region = "AU"
        case "austria", "styria": region = "AT"
        case "azerbaijan": region = "AZ"
        case "bahrain": region = circuitId == "sepang" ? "MY" : "BH"
        case "sakhir": region = "BH"
        case "barcelona-catalunya", "spain": region = "ES"
        case "belgium": region = "BE"
        case "brazil", "sao-paulo": region = "BR"
        case "caesars-palace", "dallas", "detroit", "indianapolis", "las-vegas", "miami",
             "united-states", "united-states-west": region = "US"
        case "canada": region = "CA"
        case "china": region = "CN"
        case "eifel", "germany", "luxembourg": region = "DE"
        case "emilia-romagna", "italy", "pescara", "san-marino", "tuscany": region = "IT"
        case "europe":
            switch circuitId {
            case "baku": region = "AZ"
            case "brands-hatch", "donington": region = "GB"
            case "jerez", "valencia": region = "ES"
            case "nurburgring": region = "DE"
            default: region = nil
            }
        case "france": region = "FR"
        case "hungary": region = "HU"
        case "india": region = "IN"
        case "japan", "pacific": region = "JP"
        case "korea": region = "KR"
        case "malaysia": region = "MY"
        case "mexico": region = "MX"
        case "monaco": region = "MC"
        case "morocco": region = "MA"
        case "netherlands": region = "NL"
        case "portugal": region = "PT"
        case "qatar": region = "QA"
        case "russia": region = "RU"
        case "saudi-arabia": region = "SA"
        case "singapore": region = "SG"
        case "south-africa": region = "ZA"
        case "sweden": region = "SE"
        case "switzerland": region = circuitId == "dijon" ? "FR" : "CH"
        case "turkey": region = "TR"
        default: region = nil
        }
        guard let region else { return nil }
        return region.unicodeScalars.compactMap { UnicodeScalar($0.value + 127397) }.map { String($0) }.joined()
    }
}

private struct HomeDriverPointsChart: View {
    struct Point: Identifiable {
        let id: Int
        let label: String
        let points: Double
        let colour: Color
        let position: String?
        let event: HomeDriverArchive.GrandPrix?
        let entry: HomeDriverArchive.Participation?

        var positionLabel: String {
            guard let position, !position.isEmpty else { return "—" }
            return Int(position) == nil ? position : "P\(position)"
        }

        var pointsLabel: String {
            points.formatted(.number.precision(.fractionLength(0...3)))
        }
    }

    let points: [Point]
    let seasonYear: Int?
    let blurHeight: CGFloat
    let height: CGFloat
    let showsTitle: Bool
    let fullWidth: Bool
    let openEvent: (Point) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedIndex: Int?
    @State private var hideAt: Date?
    @State private var chartWidth: CGFloat = 0
    @State private var cumulative = false
    @State private var motion: Motion?

    private var axisWidth: CGFloat { fullWidth ? HomeProfileChartAxis.ordinateWidth : 34 }

    private var showsCumulative: Bool { seasonYear != nil && cumulative }

    private var plot: Plot {
        var total = 0.0
        let values = points.map { point in
            total += point.points
            return showsCumulative ? total : point.points
        }
        return Plot(year: seasonYear, values: values, colours: points.map(\.colour), labels: points.map(\.label))
    }

    private struct Plot: Equatable {
        let year: Int?
        let values: [Double]
        let colours: [Color]
        let labels: [String]

        var interval: Double {
            let span = max(1, (values.max() ?? 0) - min(0, values.min() ?? 0)) / 3
            let order = pow(10, floor(log10(span)))
            return ([1.0, 2, 2.5, 5, 10].first { $0 * order >= span } ?? 10) * order
        }

        var ticks: [Double] {
            let step = interval
            let low = floor(min(0, values.min() ?? 0) / step) * step
            let high = ceil(max(low + step, values.max() ?? 0) / step) * step
            return Array(stride(from: low, through: high + step * 0.001, by: step))
        }

        var vertices: [Vertex] {
            let ticks = ticks
            let low = ticks.first ?? 0
            let range = (ticks.last ?? 1) - low
            return values.enumerated().map { index, value in
                Vertex(rank: CGFloat(index) / CGFloat(max(1, values.count - 1)),
                       x: (CGFloat(index) + 0.5) / CGFloat(values.count),
                       y: CGFloat((value - low) / range), colour: colours[index], opacity: 1)
            }
        }
    }

    private struct Vertex {
        let rank: CGFloat
        let x: CGFloat
        let y: CGFloat
        let colour: Color
        let opacity: Double

        func at(rank: CGFloat) -> Self {
            Vertex(rank: rank, x: x, y: y, colour: colour, opacity: opacity)
        }

        func moved(to other: Self, fraction: CGFloat) -> Self {
            Vertex(rank: rank, x: x + (other.x - x) * fraction,
                   y: y + (other.y - y) * fraction,
                   colour: colour.mix(with: other.colour, by: Double(fraction)),
                   opacity: opacity + (other.opacity - opacity) * Double(fraction))
        }

        static func sample(_ vertices: [Self], at rank: CGFloat) -> Self {
            let upper = vertices.firstIndex { $0.rank >= rank - 0.000001 } ?? vertices.count - 1
            let right = vertices[upper]
            if abs(right.rank - rank) < 0.000001 { return right }
            let left = vertices[max(0, upper - 1)]
            let span = right.rank - left.rank
            let fraction = span > 0 ? min(1, max(0, (rank - left.rank) / span)) : 0
            let position = left.moved(to: right, fraction: fraction)
            return Vertex(rank: rank, x: position.x, y: position.y, colour: position.colour, opacity: 0)
        }
    }

    private struct Motion {
        static let duration = 0.55
        let began: Date
        let from: Plot
        let to: Plot
        let start: [Vertex]
        let end: [Vertex]
        let destinationRanks: [CGFloat]

        init(from: Plot, to: Plot, vertices: [Vertex], at date: Date) {
            self.from = from
            self.to = to
            began = date
            let destination = to.vertices
            let count = max(vertices.count, destination.count)
            let ranks = (0..<count).map { CGFloat($0) / CGFloat(max(1, count - 1)) }
            let alignedStart = Self.align(vertices, to: ranks)
            let alignedEnd = Self.align(destination, to: ranks)
            start = ranks.map { Vertex.sample(alignedStart, at: $0) }
            end = ranks.map { Vertex.sample(alignedEnd, at: $0) }
            destinationRanks = alignedEnd.map(\.rank)
        }

        private static func align(_ vertices: [Vertex], to ranks: [CGFloat]) -> [Vertex] {
            vertices.enumerated().map { index, vertex in
                let slot = CGFloat(index) * CGFloat(ranks.count - 1) / CGFloat(max(1, vertices.count - 1))
                return vertex.at(rank: ranks[Int(slot.rounded())])
            }
        }

        func progress(at date: Date) -> CGFloat {
            CGFloat(min(1, max(0, date.timeIntervalSince(began) / Self.duration)))
        }

        func vertices(at date: Date) -> [Vertex] {
            let t = progress(at: date)
            let eased = t * t * (3 - 2 * t)
            return zip(start, end).map { $0.0.moved(to: $0.1, fraction: eased) }
        }
    }

    var body: some View {
        let plot = plot
        if !points.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if showsTitle || seasonYear != nil {
                    chartHeading.modifier(HomeDriverProfileScrollBlur(height: blurHeight))
                }
                chart(plot).modifier(HomeDriverProfileScrollBlur(height: blurHeight))
                .contentShape(Rectangle())
                .modifier(HomeChartInspectionGesture(update: updateSelection(at:), finish: {
                    if selectedIndex != nil { scheduleHide() }
                }))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chartWidth = $0 }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Évolution des points")
                .accessibilityValue(accessibleValue)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: select((selectedIndex ?? -1) + 1)
                    case .decrement: select((selectedIndex ?? points.count) - 1)
                    @unknown default: return
                    }
                    scheduleHide()
                }
                .overlay(alignment: .topTrailing) {
                    if let selectedIndex, points.indices.contains(selectedIndex) {
                        inspection(points[selectedIndex], total: showsCumulative ? plot.values[selectedIndex] : nil)
                            .padding(.trailing, axisWidth)
                            .modifier(HomeDriverProfileScrollBlur(height: blurHeight))
                            .transition(.opacity)
                    }
                }
            }
            .onChange(of: plot) { previous, next in animate(from: previous, to: next) }
            .task(id: motion?.began) {
                guard let began = motion?.began else { return }
                do { try await Task.sleep(for: .seconds(Motion.duration)) }
                catch { return }
                if motion?.began == began { motion = nil }
            }
            .task(id: hideAt) {
                guard let hideAt else { return }
                do { try await Task.sleep(for: .seconds(max(0, hideAt.timeIntervalSinceNow))) }
                catch { return }
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    selectedIndex = nil
                }
            }
        }
    }

    private var chartHeading: some View {
        HStack(spacing: 8) {
            if showsTitle {
                Text(showsCumulative ? "Points cumulés" : "Points marqués")
                    .font(.subheadline.weight(.semibold))
            }
            Button {
                HomeHaptics.selection()
                cumulative.toggle()
            } label: {
                Label("Cumul", systemImage: "sum")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .foregroundStyle(showsCumulative ? Color.cyan : Color.primary)
                    .modifier(HomeGlass(radius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(showsCumulative ? .isSelected : [])
            .opacity(seasonYear == nil ? 0 : 1)
            .allowsHitTesting(seasonYear != nil)
            .accessibilityHidden(seasonYear == nil)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: seasonYear == nil)
        }
    }

    private func animate(from previous: Plot, to next: Plot) {
        if previous.year != next.year {
            selectedIndex = nil
            hideAt = nil
        }
        guard !reduceMotion, !previous.values.isEmpty, !next.values.isEmpty else {
            motion = nil
            return
        }
        let now = Date.now
        let vertices = motion?.vertices(at: now) ?? previous.vertices
        motion = Motion(from: previous, to: next, vertices: vertices, at: now)
    }

    private func chart(_ plot: Plot) -> some View {
        SwiftUI.TimelineView(.animation(paused: motion == nil)) { timeline in
            let date = motion == nil ? Date.now : timeline.date
            VStack(spacing: 0) {
                Canvas { context, size in
                    drawChart(in: context, size: size, plot: plot, date: date)
                }
                .frame(height: height)
                Canvas { context, size in
                    drawAxis(in: context, size: size, plot: plot, date: date)
                }
                .frame(height: 22)
                .clipped()
            }
            .accessibilityHidden(true)
        }
    }

    private var accessibleValue: Text {
        guard let selectedIndex, points.indices.contains(selectedIndex) else {
            return Text("\(points.count) résultats")
        }
        let point = points[selectedIndex]
        if showsCumulative {
            let total = points.prefix(selectedIndex + 1).reduce(0) { $0 + $1.points }
            return Text("\(point.event?.name ?? point.label), \(point.pointsLabel) points, \(total.formatted()) points cumulés, \(point.positionLabel)")
        }
        return Text("\(point.event?.name ?? point.label), \(point.pointsLabel) points, \(point.positionLabel)")
    }

    private func updateSelection(at x: CGFloat) {
        let width = max(1, chartWidth - axisWidth)
        let relativeX = min(1, max(0, x / width))
        select(Int(relativeX * CGFloat(points.count)))
    }

    private func select(_ index: Int) {
        guard !points.isEmpty else { return }
        hideAt = nil
        let index = min(points.count - 1, max(0, index))
        guard index != selectedIndex else { return }
        HomeHaptics.tick()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
            selectedIndex = index
        }
    }

    private func scheduleHide() {
        hideAt = .now.addingTimeInterval(2)
    }

    private func drawAxis(in context: GraphicsContext, size: CGSize, plot: Plot, date: Date) {
        if let motion, motion.from.year != motion.to.year {
            let progress = motion.progress(at: date)
            drawLabels(motion.from, in: context, size: size, progress: progress, outgoing: true)
            drawLabels(plot, in: context, size: size, progress: progress, outgoing: false)
        } else {
            drawLabels(plot, in: context, size: size, progress: 1, outgoing: false)
        }
    }

    private func drawLabels(_ plot: Plot, in context: GraphicsContext, size: CGSize,
                            progress: CGFloat, outgoing: Bool) {
        let pitch = max(1, size.width - axisWidth) / CGFloat(max(1, plot.labels.count))
        if plot.year == nil {
            let tickWidth = CGFloat(max(0, plot.labels.count - 1)) * pitch
            for tick in HomeProfileChartAxis.yearTicks(plot.labels, width: tickWidth, spacing: 30) {
                let text = context.resolve(Text(String(tick.year)).font(.system(size: 10)).foregroundColor(.secondary))
                let half = text.measure(in: size).width / 2
                let x = max(half, min(size.width - half, pitch / 2 + tick.fraction * tickWidth))
                drawAxisLabel(text, at: x, position: tick.fraction, in: context, height: size.height,
                              progress: progress, outgoing: outgoing)
            }
            return
        }
        let showsEveryFlag = fullWidth && plot.year != nil
        let labelStride = showsEveryFlag ? 1 : max(1, Int(ceil(14 / pitch)))
        let fontSize = min(14, max(9, pitch * 0.82))
        for (index, label) in plot.labels.enumerated() where index.isMultiple(of: labelStride) || index == plot.labels.count - 1 {
            if index != 0, index != plot.labels.count - 1,
               plot.labels.count - 1 - index < labelStride { continue }
            let text = showsEveryFlag
                ? HomeProfileChartAxis.flag(label, in: context, size: size, slotWidth: pitch)
                : context.resolve(Text(verbatim: label).font(.system(size: fontSize)).foregroundColor(.secondary))
            let half = text.measure(in: size).width / 2
            let x = max(half, min(size.width - half, (CGFloat(index) + 0.5) * pitch))
            drawAxisLabel(text, at: x, position: CGFloat(index) / CGFloat(max(1, plot.labels.count - 1)),
                          in: context, height: size.height, progress: progress, outgoing: outgoing)
        }
    }

    private func drawAxisLabel(_ text: GraphicsContext.ResolvedText, at x: CGFloat, position: CGFloat,
                               in context: GraphicsContext, height: CGFloat, progress: CGFloat, outgoing: Bool) {
        let delay = position * 0.44
        let local = min(1, max(0, (progress - delay) / 0.56))
        let phase = local * local * (3 - 2 * local)
        let offset = outgoing ? phase : phase - 1
        context.draw(text, at: CGPoint(x: x, y: height * (0.5 + offset)))
    }

    private func drawChart(in context: GraphicsContext, size: CGSize, plot: Plot, date: Date) {
        let width = max(1, size.width - axisWidth)
        let top: CGFloat = 9
        let bottom = size.height - 6
        let vertices = motion?.vertices(at: date) ?? plot.vertices
        let locations = vertices.map { vertex in
            CGPoint(x: vertex.x * width, y: bottom - vertex.y * (bottom - top))
        }
        if let motion, motion.from.ticks != plot.ticks {
            let progress = Double(motion.progress(at: date))
            var outgoing = context
            outgoing.opacity = 1 - progress
            drawGrid(motion.from.ticks, in: outgoing, width: width, top: top, bottom: bottom)
            var incoming = context
            incoming.opacity = progress
            drawGrid(plot.ticks, in: incoming, width: width, top: top, bottom: bottom)
        } else {
            drawGrid(plot.ticks, in: context, width: width, top: top, bottom: bottom)
        }

        let selectedRank = selectedIndex.flatMap { index -> CGFloat? in
            guard plot.values.indices.contains(index) else { return nil }
            if let motion, motion.destinationRanks.indices.contains(index) { return motion.destinationRanks[index] }
            return CGFloat(index) / CGFloat(max(1, plot.values.count - 1))
        }
        let selection = selectedRank.flatMap { rank in vertices.firstIndex { abs($0.rank - rank) < 0.000001 } }
        if let selection {
            let x = locations[selection].x
            let guide = Path { path in
                path.move(to: CGPoint(x: x, y: top))
                path.addLine(to: CGPoint(x: x, y: bottom))
            }
            context.stroke(guide, with: .color(.white.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }

        for index in locations.indices.dropFirst() {
            let start = locations[index - 1]
            let end = locations[index]
            let line = Path { path in
                path.move(to: start)
                path.addLine(to: end)
            }
            let gradient = Gradient(colors: [vertices[index - 1].colour, vertices[index].colour])
            context.stroke(line, with: .linearGradient(gradient, startPoint: start, endPoint: end),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }

        let pitch = width / CGFloat(max(1, plot.values.count))
        for (index, point) in locations.enumerated() {
            let vertex = vertices[index]
            guard vertex.opacity > 0 else { continue }
            let radius: CGFloat = index == selection ? 4.5 : min(3, pitch * 0.22)
            let circle = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius,
                                               width: 2 * radius, height: 2 * radius))
            context.fill(circle, with: .color(vertex.colour.opacity(vertex.opacity)))
            if index == selection {
                context.stroke(circle, with: .color(.white), lineWidth: 1)
            }
        }
    }

    private func drawGrid(_ ticks: [Double], in context: GraphicsContext,
                          width: CGFloat, top: CGFloat, bottom: CGFloat) {
        let low = ticks.first ?? 0
        let range = (ticks.last ?? 1) - low
        for tick in ticks {
            let y = bottom - CGFloat((tick - low) / range) * (bottom - top)
            let line = Path { path in
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: width, y: y))
            }
            context.stroke(line, with: .color(.white.opacity(0.15)), lineWidth: 0.7)
            let text = tick.formatted(.number.precision(.fractionLength(0...2)))
            let label = HomeProfileChartAxis.fittedLabel(text, in: context, size: .init(width: width + axisWidth, height: bottom + 6),
                                                        fontSize: 9, maxWidth: axisWidth - (fullWidth ? 10 : 5),
                                                        monospaced: true)
            let labelX = fullWidth ? width + 4 : width + axisWidth - 2
            context.draw(label, at: CGPoint(x: labelX, y: y), anchor: fullWidth ? .leading : .trailing)
        }
    }

    @ViewBuilder
    private func inspection(_ point: Point, total: Double?) -> some View {
        if point.event != nil {
            Button {
                HomeHaptics.navigation()
                openEvent(point)
            } label: {
                inspectionLabel(point, total: total)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Ouvrir le détail du Grand Prix")
        } else {
            inspectionLabel(point, total: total)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func inspectionLabel(_ point: Point, total: Double?) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: point.event?.name ?? point.label)
                    .font(.caption.weight(.semibold))
                HStack(spacing: 6) {
                    if let event = point.event {
                        Text("Manche \(event.round)")
                    }
                    Text("\(point.pointsLabel) pts")
                    Text(verbatim: point.positionLabel)
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                if let total {
                    Text("\(total.formatted(.number.precision(.fractionLength(0...3)))) pts cumulés")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.cyan)
                }
            }
            if point.event != nil {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .modifier(HomeGlass(radius: 16))
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }
}

private struct HomeDriverGrandPrixDetail: View {
    let event: HomeDriverArchive.GrandPrix
    let point: HomeDriverPointsChart.Point
    let archive: HomeDriverArchive
    let serverURL: URL

    let close: () -> Void
    @State private var analysis: [FormuliveHomeCircuit] = []
    @State private var circuitID: String?
    @State private var showsAnalysis = false
    @State private var entrance = HomeLapChartEntrance()
    @State private var replay: HomeLapReplayRequest?

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Button(action: close) {
                    Image(systemName: "chevron.left")
                        .frame(width: 44, height: 44)
                        .modifier(HomeGlass(radius: 22))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Retour au profil")
                Text(verbatim: event.name).font(.headline)
                Spacer()
            }
            .padding(.horizontal, 16)
            List {
                Section {
                    LabeledContent("Manche", value: event.round.formatted())
                    LabeledContent("Date", value: event.date)
                    LabeledContent("Points marqués", value: point.pointsLabel)
                    LabeledContent("Résultat", value: point.positionLabel)
                    if circuitID != nil {
                        Button("Ouvrir l’analyse du Grand Prix", systemImage: "chart.xyaxis.line") {
                            HomeHaptics.navigation()
                            showsAnalysis = true
                        }
                    }
                }
                if let entry = point.entry {
                    Section("Sessions") {
                        HomeDriverEventResults(entry: entry, archive: archive)
                    }
                }
            }
            .scrollContentBackground(.hidden)
        }
        .background { Color.black.ignoresSafeArea() }
        .task {
            guard event.year >= 2018 else { return }
            await loadCircuit()
        }
        .overlay {
            if showsAnalysis {
                ZStack {
                    Color.black.ignoresSafeArea()
                    FormuliveCircuitBrowser(season: .constant(event.year), lapChartEntrance: $entrance,
                                            seasons: [event.year], suppliedCircuits: analysis,
                                            serverURL: serverURL, initialCircuitID: circuitID,
                                            back: {
                                                showsAnalysis = false
                                                replay = nil
                                            }, onLapReplay: { replay = $0 },
                                            onListVisibilityChanged: { _ in })
                        .allowsHitTesting(replay == nil)
                        .accessibilityHidden(replay != nil)
                    if let replay {
                        HomeBestLapReplay(session: replay.session, serverURL: replay.serverURL,
                                          eventTitle: replay.eventTitle, rows: replay.results.replayRows,
                                          onClose: { self.replay = nil })
                    }
                }
                .preferredColorScheme(.dark)
            }
        }
    }

    private func loadCircuit() async {
        let cache = HomeCircuitCatalogCache.shared
        if let cached = await cache.read(season: event.year, serverURL: serverURL), selectCircuit(in: cached) {
            return
        }
        guard let loaded = try? await FormuliveFIACatalog.load(season: event.year, serverURL: serverURL),
              !Task.isCancelled else { return }
        if selectCircuit(in: loaded) {
            await cache.write(loaded, season: event.year, serverURL: serverURL)
        }
    }

    @discardableResult
    private func selectCircuit(in circuits: [FormuliveHomeCircuit]) -> Bool {
        let name = HomeDriverArchive.nameKey(event.name)
        let matchingNames = circuits.filter { HomeDriverArchive.nameKey($0.title) == name }
        let matchingRound = circuits.filter { circuit in
            circuit.information.contains { $0.id == "round" && Int($0.value) == event.round }
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        let matchingDates = circuits.filter { circuit in
            guard let end = circuit.endsAt ?? circuit.startsAt else { return false }
            return formatter.string(from: end) == event.date
        }
        let match = [matchingNames, matchingDates, matchingRound].first { $0.count == 1 }?.first
        guard let match else { return false }
        circuitID = match.id
        analysis = circuits
        return true
    }
}

private struct HomeDriverEventResults: View {
    let entry: HomeDriverArchive.Participation
    let archive: HomeDriverArchive

    var body: some View {
        ForEach(HomeDriverArchive.Participation.Session.allCases, id: \.self) { session in
            if let rows = entry.sessions[session], !rows.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(session.title).font(.subheadline.weight(.semibold))
                    ForEach(rows.indices, id: \.self) { index in
                        Text(verbatim: resultDescription(rows[index], session: session))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func resultDescription(_ row: HomeDriverArchive.Participation.Result,
                                   session: HomeDriverArchive.Participation.Session) -> String {
        var fields: [String] = []
        if let position = row.positionText { fields.append(Int(position) == nil ? position : "P\(position)") }
        if let number = row.driverNumber { fields.append("#\(number)") }
        if let constructor = row.constructorId, let team = archive.constructors[constructor] { fields.append(team) }
        if let entrants = row.entrantIds {
            fields.append(contentsOf: entrants.compactMap { archive.entrants[$0] })
        }
        if let grid = row.gridPositionText { fields.append("Grille \(grid)") }
        if let gained = row.positionsGained, gained != 0 { fields.append("\(gained.formatted(.number.sign(strategy: .always()))) places") }
        if let stop = row.stop { fields.append("Arrêt \(stop)") }
        if let lap = row.lap { fields.append("T\(lap)") }
        if let laps = row.laps { fields.append("\(laps) tours") }
        if let time = row.time { fields.append(time) }
        if let gap = row.gap { fields.append(gap) }
        if let time = row.q1 { fields.append("Q1 \(time)") }
        if let time = row.q2 { fields.append("Q2 \(time)") }
        if let time = row.q3 { fields.append("Q3 \(time)") }
        if session == .race || session == .sprint {
            fields.append("\((row.points ?? 0).formatted()) pts d’époque")
            if let modern = row.modernPoints {
                fields.append("\(modern.formatted(.number.precision(.fractionLength(0...2)))) pts 2026")
            }
        } else if let points = row.points {
            fields.append("\(points.formatted()) pts")
        }
        if row.polePosition == true { fields.append("Pole") }
        if row.fastestLap == true { fields.append("Meilleur tour") }
        if row.grandSlam == true { fields.append("Grand chelem") }
        if row.driverOfTheDay == true { fields.append("Pilote du jour") }
        if row.sharedCar == true { fields.append("Voiture partagée") }
        if let penalty = row.timePenalty { fields.append("Pénalité \(penalty)") }
        if let reason = row.reasonRetired { fields.append(reason) }
        return fields.joined(separator: " · ")
    }
}

/// An explicit empty state until the destination builder supplies real screens.
struct FormuliveHomePendingView: View {
    let route: FormuliveHomeRoute
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: route.symbol)
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(route.tint)
            Text(route.title).font(.title2.weight(.semibold))
            Text("Cette rubrique n’est pas encore connectée.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { HomeBackground() }
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
// MARK: - Appearance
private struct HomeBackground: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black
            RadialGradient(
                colors: [Color(red: 0.06, green: 0.14, blue: 0.18), .clear],
                center: .topLeading, startRadius: 0, endRadius: 550
            )
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
@MainActor
private enum HomeHaptics {
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static let navigationGenerator = UIImpactFeedbackGenerator(style: .soft)
    private static var lastTick = -Double.infinity

    static func selection() {
        selectionGenerator.selectionChanged()
    }

    static func navigation() {
        navigationGenerator.impactOccurred()
    }

    static func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastTick >= 0.085 else { return }
        lastTick = now
        selection()
    }
}

private extension Binding where Value: Equatable {
    @MainActor
    var homeHapticSelection: Binding<Value> {
        Binding(get: { self.wrappedValue }, set: { value in
            guard value != self.wrappedValue else { return }
            HomeHaptics.selection()
            self.wrappedValue = value
        })
    }
}

private struct HomeGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let radius: CGFloat
    var clear = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color(white: 0.09), in: shape)
                .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.7) }
        } else if #available(iOS 26.0, *) {
            content.glassEffect(clear ? .clear : .regular, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
                .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.7) }
        }
    }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }
}
private struct HomePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}
private struct HomeEntrance: ViewModifier {
    let visible: Bool
    let reduceMotion: Bool
    let delay: Double
    func body(content: Content) -> some View {
        content
            .opacity(visible ? 1 : 0)
            .scaleEffect(visible || reduceMotion ? 1 : 0.94)
            .offset(y: visible || reduceMotion ? 0 : 12)
            .animation(
                reduceMotion ? nil : .spring(response: 0.48, dampingFraction: 0.88).delay(delay),
                value: visible
            )
    }
}
#Preview {
    HomeView()
}

// MARK: - Calendrier des circuits

nonisolated struct FormuliveHomeCircuit: Identifiable, Codable, Equatable, Sendable {
    nonisolated struct Information: Identifiable, Codable, Equatable, Sendable {
        let id: String
        let label: String
        let value: String
    }

    let id: String
    let title: String
    let subtitle: String
    let shortCode: String
    let points: [CGPoint]
    var information: [Information] = []
    var startsAt: Date?
    var endsAt: Date?
    var countryCode: String?
    var fiaDocumentFolder: String?

    var hasData: Bool {
        points.count > 1 && (startsAt.map { $0 <= Date() } ?? true)
    }

    var dateLabel: String? {
        guard let startsAt else { return nil }
        let format = Date.FormatStyle().day().month(.abbreviated)
        guard let endsAt, !Calendar.current.isDate(startsAt, inSameDayAs: endsAt) else {
            return startsAt.formatted(format)
        }
        return "\(startsAt.formatted(format)) – \(endsAt.formatted(format))"
    }
}

nonisolated private struct HomeCircuitListSnap: ScrollTargetBehavior {
    static let pitch: CGFloat = 72
    let count: Int

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let index = (target.rect.minY / Self.pitch).rounded()
        target.rect.origin.y = min(max(0, index), CGFloat(max(0, count - 1))) * Self.pitch
    }
}

private struct HomeLapChartEntrance {
    var axes: Date?
    var legend: Date?
    var sessionKey: Int?
    var traces: Date?
    var performance: Date?
    var tyres: Date?
}

private enum HomeCircuitDetailPage: Int, CaseIterable, Hashable {
    case results, lapTimes, performance, tyreEvolution, trackPositions, decisions

    var usesCompactPreview: Bool { self != .results && self != .decisions }

    var title: LocalizedStringKey {
        switch self {
        case .results: "Résultats"
        case .decisions: "Décisions FIA"
        case .lapTimes: "Chronos par pilote"
        case .performance: "Comparatif des performances"
        case .tyreEvolution: "Évolution des gommes"
        case .trackPositions: "Positions en piste"
        }
    }

    var icon: String {
        switch self {
        case .results: "list.number"
        case .decisions: "flag.checkered"
        case .lapTimes: "stopwatch"
        case .performance: "chart.bar.xaxis"
        case .tyreEvolution: "circle.dotted"
        case .trackPositions: "arrow.up.arrow.down"
        }
    }
}

private struct HomeCircuitPagePickerMetrics: DynamicProperty {
    @Environment(\.appBottomMenuTrailingSpace) private var menuTrailingSpace
    @Environment(\.appBottomControlsOffset) private var menuControlsOffset

    private let clearance: CGFloat = 2
    private let preferredHeight: CGFloat = 24

    var centerInset: CGFloat {
        guard menuTrailingSpace > 8 else { return 16 }
        // MainTabView reserves the collapsed diameter plus its 8-point gap.
        let menuRadius = (menuTrailingSpace - 8) / 2
        return max(7, 16 + menuRadius - menuControlsOffset)
    }

    var height: CGFloat { min(preferredHeight, 2 * (centerInset - clearance)) }
    var compactCenterInset: CGFloat { max(centerInset, height + clearance) }
    var controlsBottomInset: CGFloat { compactCenterInset + height + 3 }
}

private struct HomeCircuitFooterClearance: ViewModifier {
    private var picker = HomeCircuitPagePickerMetrics()

    func body(content: Content) -> some View {
        content.padding(.bottom, picker.controlsBottomInset)
    }
}

private struct HomeCircuitPagePicker: View {
    let selected: HomeCircuitDetailPage
    let select: (HomeCircuitDetailPage) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var highlightUntil: Date?
    @State private var lastInteraction = Date.now
    @State private var dotsDimmed = false
    @GestureState private var scrubbing = false
    @GestureState private var menuSelection: HomeCircuitDetailPage?

    private let slot: CGFloat = 14
    private var metrics = HomeCircuitPagePickerMetrics()
    private let compactPadding: CGFloat = 10
    private let menuWidth: CGFloat = 250
    private let menuRowHeight: CGFloat = 40
    private var menuHeight: CGFloat { CGFloat(HomeCircuitDetailPage.allCases.count) * menuRowHeight + 25 }
    private let margin: CGFloat = 16
    private let menuBottomInset: CGFloat = 23

    private var compactWidth: CGFloat {
        slot * CGFloat(HomeCircuitDetailPage.allCases.count) + 2 * compactPadding
    }

    private var showsGlass: Bool { expanded || scrubbing || highlightUntil != nil }

    var body: some View {
        GeometryReader { geometry in
            picker(in: geometry.size)
        }
        .onChange(of: selected) { highlight() }
        .task(id: highlightUntil) { await fadeAtRest() }
        .task(id: lastInteraction) { await dimDotsAtRest() }
        .onChange(of: scrubbing) {
            if !scrubbing { registerInteraction() }
        }
    }

    private func picker(in size: CGSize) -> some View {
        let expandedWidth = min(menuWidth, max(compactWidth, size.width - 2 * margin))
        let width = expanded ? expandedWidth : compactWidth + metrics.height
        let height = expanded ? menuHeight : metrics.height * 2
        let x = expanded ? margin + width / 2 : size.width / 2
        let centerInset = expanded ? menuBottomInset + height / 2 : metrics.compactCenterInset
        let y = size.height - centerInset
        return ZStack {
            if expanded {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { setExpanded(false) }
                    .accessibilityHidden(true)
            }
            surface(width: width, height: height)
                .position(x: x, y: y)
        }
    }

    private func surface(width: CGFloat, height: CGFloat) -> some View {
        let radius = expanded ? 33 : height / 2
        return ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(.black.opacity(0.68))
                .frame(width: width, height: height)
                .modifier(HomeGlass(radius: radius))
                .opacity(showsGlass ? 1 : 0)
                .animation(.easeInOut(duration: 0.18), value: showsGlass)
                .allowsHitTesting(false)
            if expanded {
                pageList(width: width - 20)
                    .frame(width: width, height: height)
                    .accessibilityAction(.escape) { setExpanded(false) }
                    .transition(.opacity)
            } else {
                dots(width: width, height: height)
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: height)
    }

    private func dots(width: CGFloat, height: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(HomeCircuitDetailPage.allCases, id: \.self) { page in
                dot(page).frame(width: slot, height: metrics.height)
            }
        }
        .animation(nil, value: selected)
        .opacity(dotsDimmed && !scrubbing ? 0.50 : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: dotsDimmed && !scrubbing)
        .frame(width: width, height: height)
        .contentShape(Capsule())
        .gesture(dotGesture(width: width))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Vues du Grand Prix")
        .accessibilityValue(Text(selected.title))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { setExpanded(true) }
    }

    private func dotGesture(width: CGFloat) -> some Gesture {
        let pages = HomeCircuitDetailPage.allCases
        let firstSlot = (width - slot * CGFloat(pages.count)) / 2
        func page(at x: CGFloat) -> HomeCircuitDetailPage {
            let index = Int(floor((x - firstSlot) / slot))
            return pages[min(pages.count - 1, max(0, index))]
        }
        func isHorizontal(_ value: DragGesture.Value) -> Bool {
            abs(value.translation.width) >= 3 && abs(value.translation.width) >= abs(value.translation.height)
        }
        return DragGesture(minimumDistance: 0)
            .updating($scrubbing) { value, active, _ in
                if isHorizontal(value) { active = true }
            }
            .onChanged { value in
                if scrubbing || isHorizontal(value) { select(page(at: value.location.x)) }
            }
            .onEnded { value in
                if scrubbing || isHorizontal(value) {
                    select(page(at: value.location.x))
                    highlight()
                } else if hypot(value.translation.width, value.translation.height) < 6 {
                    setExpanded(true)
                }
            }
    }

    private func pageList(width: CGFloat) -> some View {
        let pages = HomeCircuitDetailPage.allCases
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(pages, id: \.self) { page in
                pageRow(page)
                    .frame(width: width)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(page == selected ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { choose(page) }
            }
        }
        .background(alignment: .topLeading) {
            Capsule()
                .fill(.white.opacity(0.13))
                .frame(height: menuRowHeight)
                .offset(y: CGFloat((menuSelection ?? selected).rawValue) * menuRowHeight)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: menuSelection)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .updating($menuSelection) { value, selection, _ in
                selection = menuPage(at: value.location, width: width)
            }
            .onEnded { value in
                if let page = menuPage(at: value.location, width: width) { choose(page) }
            })
        .onChange(of: menuSelection) { previous, current in
            if let previous, let current, previous != current { HomeHaptics.tick() }
        }
    }

    private func menuPage(at point: CGPoint, width: CGFloat) -> HomeCircuitDetailPage? {
        guard point.x >= 0, point.x <= width, point.y >= 0 else { return nil }
        return HomeCircuitDetailPage(rawValue: Int(point.y / menuRowHeight))
    }

    private func choose(_ page: HomeCircuitDetailPage) {
        setExpanded(false, feedback: page == selected)
        select(page)
    }

    private func pageRow(_ page: HomeCircuitDetailPage) -> some View {
        HStack(spacing: 9) {
            Image(systemName: page.icon)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(page.title)
                .font(.subheadline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            dot(page)
                .frame(width: 10)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .frame(height: menuRowHeight)
    }

    private func dot(_ page: HomeCircuitDetailPage) -> some View {
        Circle()
            .fill(.white.opacity(page == selected ? 1 : 0.34))
            .frame(width: page == selected ? 7 : 5, height: page == selected ? 7 : 5)
    }

    private func setExpanded(_ value: Bool, feedback: Bool = true) {
        guard value != expanded else { return }
        if feedback { HomeHaptics.navigation() }
        let revealDelay = value && !showsGlass ? 0.12 : 0
        highlight()
        let motion = Animation.spring(response: 0.36, dampingFraction: 0.84).delay(revealDelay)
        withAnimation(reduceMotion ? nil : motion) { expanded = value }
    }

    private func highlight() {
        registerInteraction()
        highlightUntil = lastInteraction.addingTimeInterval(1.25)
    }

    private func registerInteraction() {
        lastInteraction = .now
        dotsDimmed = false
    }

    private func dimDotsAtRest() async {
        let interaction = lastInteraction
        let deadline = interaction.addingTimeInterval(5)
        do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
        catch { return }
        if !Task.isCancelled, lastInteraction == interaction { dotsDimmed = true }
    }

    private func fadeAtRest() async {
        guard let deadline = highlightUntil else { return }
        do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
        catch { return }
        if !Task.isCancelled, highlightUntil == deadline { highlightUntil = nil }
    }
}

private struct HomeLapInspectorContent: Equatable {
    enum Axis: Hashable { case time, duration }

    struct Reading: Identifiable, Equatable {
        let id: String
        let value: String
    }

    struct Driver: Identifiable, Equatable {
        let id: Int
        let code: String
        let duration: Double
        let colour: String?
    }

    let axis: Axis
    let title: String
    var flag: CircuitRaceFlag? = nil
    var flagTitle: String? = nil
    var readings: [Reading] = []
    var drivers: [Driver] = []
    var closing = false

    var icon: String { axis == .time ? "clock" : "stopwatch" }
    var width: CGFloat { axis == .time ? 174 : 256 }
    var height: CGFloat {
        if axis == .time { return 173 }
        let rows = max(1, (drivers.count + 3) / 4)
        return 58 + CGFloat(rows) * 31
    }
}

private struct HomeLapInspectorBubble: View {
    let content: HomeLapInspectorContent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false
    @State private var expanded = false

    var body: some View {
        let open = reduceMotion ? !content.closing : expanded
        ZStack(alignment: .topLeading) {
            details
                .frame(width: content.width, height: content.height, alignment: .topLeading)
                .opacity(open ? 1 : 0)
                .accessibilityHidden(!open)
            Image(systemName: content.icon)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .opacity(open ? 0 : 1)
        }
        .frame(width: open ? content.width : 44, height: open ? content.height : 44, alignment: .topLeading)
        .clipped()
        .modifier(HomeGlass(radius: open ? 18 : 22))
        .offset(x: arrived || reduceMotion ? 0 : 80, y: arrived || reduceMotion ? 0 : -150)
        .opacity(reduceMotion && content.closing ? 0 : 1)
        .animation(.easeOut(duration: 0.18), value: reduceMotion && content.closing)
        .task(id: content.closing) { await animateBubble() }
    }

    private func animateBubble() async {
        guard !reduceMotion else { return }
        do {
            if content.closing {
                withAnimation(.easeInOut(duration: 0.20)) { expanded = false }
                try await Task.sleep(for: .milliseconds(200))
                withAnimation(.easeIn(duration: 0.22)) { arrived = false }
            } else {
                try await Task.sleep(for: .milliseconds(16))
                withAnimation(.easeOut(duration: 0.22)) { arrived = true }
                try await Task.sleep(for: .milliseconds(130))
                withAnimation(.spring(response: 0.31, dampingFraction: 0.84)) { expanded = true }
            }
        } catch { return }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(content.title, systemImage: content.icon)
                .font(.subheadline.weight(.semibold)).monospacedDigit()
            if let flagTitle = content.flagTitle {
                Label(flagTitle, systemImage: "flag.fill")
                    .foregroundStyle(content.flag?.colour ?? .secondary)
            }
            ForEach(content.readings) { reading in
                HStack(spacing: 8) {
                    Text(reading.id).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(reading.value).monospacedDigit()
                }
            }
            if content.axis == .duration {
                Text(content.drivers.isEmpty ? "Aucun chrono à ± 0,25 s" : "Pilotes à ± 0,25 s")
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 3) {
                    ForEach(content.drivers) { driver in
                        VStack(spacing: 1) {
                            Text(driver.code).fontWeight(.semibold)
                                .foregroundStyle(HomeLapTimesChart.teamColour(driver.colour) ?? .white)
                            Text(HomeSessionArchive.formatted(driver.duration)).monospacedDigit()
                        }
                        .frame(height: 28)
                    }
                }
            }
        }
        .font(.caption2)
        .padding(11)
    }
}

private struct FormuliveCircuitBrowser: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var circuitTitleSize: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var circuitDateSize: CGFloat = 12
    @State private var selectedID: FormuliveHomeCircuit.ID?
    @State private var openedCircuitID: FormuliveHomeCircuit.ID?
    @State private var isExpanded = true
    @State private var detailPage: HomeCircuitDetailPage = .results
    @State private var departingPage: HomeCircuitDetailPage?
    @State private var detailPageMotionID = 0
    @State private var lapInspector: HomeLapInspectorContent?
    @State private var bottomSafeArea: CGFloat = 0
    @State private var timelinePosition: CGFloat?
    @State private var settledPreviewID: String?
    @State private var previewMotion: PreviewMotion?
    @State private var previewTravel: CGFloat = 0
    @State private var timelineSampleTime: TimeInterval?
    @State private var timelineSpeed: Double = 0

    private struct PreviewMotion {
        let id = UUID()
        let from: FormuliveHomeCircuit
        let to: FormuliveHomeCircuit
        let forward: Bool
        let duration: Double
    }
    private let timelineWidth: CGFloat = 94
    private let previewHeight: CGFloat = 126
    private var detailPreviewHeight: CGFloat { detailPage.usesCompactPreview ? previewHeight / 2 : previewHeight }
    @Environment(\.displayScale) private var displayScale
    @State private var listTopY: CGFloat = 0
    @State private var rowsVisible = false
    @State private var listPosition: CGFloat = 0

    @State private var loadedCircuits: [FormuliveHomeCircuit] = []
    @State private var loadError: String?
    @State private var isLoading = true
    @State private var showsLoadingIndicator = false
    @State private var loadAttempt = 0
    @Namespace private var circuitZoom

    @Binding var season: Int
    @Binding var lapChartEntrance: HomeLapChartEntrance
    let seasons: [Int]
    let suppliedCircuits: [FormuliveHomeCircuit]?
    let serverURL: URL
    var initialCircuitID: FormuliveHomeCircuit.ID? = nil
    let back: () -> Void
    let onLapReplay: (HomeLapReplayRequest) -> Void
    let onListVisibilityChanged: (Bool) -> Void

    private var circuits: [FormuliveHomeCircuit] { suppliedCircuits ?? loadedCircuits }

    private var selectedIndex: Int {
        circuits.firstIndex { $0.id == selectedID } ?? 0
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button(action: goBack) {
                    Image(systemName: "chevron.left")
                        .frame(width: 44, height: 44)
                        .modifier(HomeGlass(radius: 22))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Retour"))
                Text("Analyse des Grands Prix").font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer()
                Menu {
                    Picker("Saison", selection: $season.homeHapticSelection) {
                        ForEach(seasons, id: \.self) { year in
                            Text(String(year)).tag(year)
                        }
                    }
                } label: {
                    Label(String(season), systemImage: "chevron.down")
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline.monospacedDigit())
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .modifier(HomeGlass(radius: 22))
                }
                .tint(.white)
                .accessibilityLabel(Text("Saison \(String(season))"))

            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY + 8 } action: { listTopY = $0 }
            .zIndex(1)

            if let circuit = displayedCircuit {
                ZStack(alignment: .top) {
                    if let openedCircuitID,
                       let previous = circuits.first(where: { $0.id == openedCircuitID }) {
                        let visibleCircuit = isExpanded ? previous : circuit
                        VStack(spacing: 14) {
                            Group {
                                if isExpanded {
                                    preview(visibleCircuit, compact: detailPage.usesCompactPreview)
                                } else {
                                    scrollingPreview(visibleCircuit)
                                }
                            }
                            .padding(.leading, timelineWidth + 8)
                            .simultaneousGesture(DragGesture(minimumDistance: 26).onEnded(changeDetailPage))
                            .accessibilityAction(named: Text("Page suivante")) { moveDetailPage(by: 1) }
                            .accessibilityAction(named: Text("Page précédente")) { moveDetailPage(by: -1) }

                            HomeFIADecisionPanel(
                                circuit: previous, season: season, serverURL: serverURL,
                                fadeReach: 14 + previewHeight / 3, bottomSafeArea: bottomSafeArea,
                                detailPage: detailPage, departingPage: departingPage,
                                onPageSwipe: changeDetailPage,
                                onLapReplay: onLapReplay, lapChartEntrance: $lapChartEntrance,
                                lapInspector: $lapInspector
                            )
                                .id("\(serverURL)|\(season)|\(previous.id)")
                                .padding(.bottom, !isExpanded && detailPage == .decisions ? -bottomSafeArea : 0)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .overlay(alignment: .topLeading) { timeline }
                        .blur(radius: isExpanded ? 4 : 0)
                        .overlay {
                            Color.black.opacity(isExpanded ? 0.42 : 0)
                                .allowsHitTesting(false)
                        }
                        .allowsHitTesting(!isExpanded)
                        .accessibilityHidden(isExpanded)
                        .transition(circuitPageTransition)
                    }
                    if isExpanded {
                        circuitList
                            .transition(.asymmetric(
                                insertion: .identity,
                                removal: reduceMotion ? .opacity : .offset(y: 30).combined(with: .opacity)
                            ))
                            .zIndex(1)
                    }
                }
            } else if let loadError {
                ContentUnavailableView {
                    Label("Chargement impossible", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Réessayer") {
                        HomeHaptics.selection()
                        loadAttempt += 1
                    }
                        .buttonStyle(.bordered)
                }
            } else if isLoading, suppliedCircuits == nil {
                Group {
                    if showsLoadingIndicator {
                        ProgressView("Chargement des circuits…")
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "Aucun circuit disponible",
                    systemImage: "flag.checkered"
                )
            }

        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomSafeArea = $0 }
        .background {
            if openedCircuitID != nil {
                Color.black
                    .ignoresSafeArea()
                    .transition(circuitPageTransition)
            }
        }
        .overlay(alignment: .trailing) { rightPageSwipeZone }
        .overlay(alignment: .bottom) { detailPagePicker }
        .overlay(alignment: .topTrailing) {
            if !isExpanded, detailPage == .lapTimes, let lapInspector {
                HomeLapInspectorBubble(content: lapInspector)
                    .id(lapInspector.axis)
                    .padding(.top, 8)
                    .padding(.trailing, 12)
                    .allowsHitTesting(false)
                    .transition(.identity)
            }
        }
        .onChange(of: detailPage) {
            if detailPage != .lapTimes { lapInspector = nil }
        }
        .task(id: detailPageMotionID) {
            guard departingPage != nil else { return }
            do { try await Task.sleep(for: .milliseconds(270)) }
            catch { return }
            guard !Task.isCancelled else { return }
            departingPage = nil
        }
        .onChange(of: openedCircuitID) { lapInspector = nil }
        .onChange(of: isExpanded) {
            if isExpanded { lapInspector = nil }
        }
        .onAppear {
            if openedCircuitID == nil, let initialCircuitID, circuits.contains(where: { $0.id == initialCircuitID }) {
                selectedID = initialCircuitID
                openedCircuitID = initialCircuitID
                isExpanded = false
            }
        }
        .task(id: loadAttempt) { await loadCircuits() }
        .task(id: isLoading && circuits.isEmpty && suppliedCircuits == nil) {
            showsLoadingIndicator = false
            guard isLoading, circuits.isEmpty, suppliedCircuits == nil else { return }
            do {
                try await Task.sleep(for: .seconds(1))
                try Task.checkCancellation()
                guard isLoading, circuits.isEmpty else { return }
                showsLoadingIndicator = true
            } catch {
                // The cache or server supplied a list before the delay elapsed.
            }
        }
        .onChange(of: isExpanded, initial: true) {
            onListVisibilityChanged(isExpanded && openedCircuitID == nil)
            if !isExpanded { rowsVisible = false }
            settledPreviewID = displayedCircuit?.id
            previewMotion = nil
        }
        .onChange(of: displayedCircuit?.id) { oldID, _ in
            movePreviewIfNeeded(previousID: oldID)
        }
        .task(id: previewMotion?.id) {
            guard let motion = previewMotion else { return }
            do {
                // Render the start positions before beginning the independent motion.
                try await Task.sleep(for: .milliseconds(20))
                withAnimation(.timingCurve(0.48, 0.08, 0.84, 0.44, duration: motion.duration)) {
                    previewTravel = 1
                }
                try await Task.sleep(for: .seconds(motion.duration))
            } catch { return }
            guard previewMotion?.id == motion.id else { return }
            settledPreviewID = motion.to.id
            previewMotion = nil
            movePreviewIfNeeded(previousID: motion.to.id)
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var detailPagePicker: some View {
        if !isExpanded, openedCircuitID != nil {
            HomeCircuitPagePicker(selected: detailPage, select: selectDetailPage)
        }
    }

    @ViewBuilder
    private var rightPageSwipeZone: some View {
        if !isExpanded, detailPage == .lapTimes || detailPage == .trackPositions {
            Color.clear
                .frame(width: HomeLapTimesChart.pageSwipeEdge)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 26).onEnded(changeDetailPage))
                .padding(.top, 60)
                .accessibilityHidden(true)
        }
    }

    private var circuitPageTransition: AnyTransition { .opacity }

    private func goBack() {
        if isExpanded, let openedCircuitID {
            HomeHaptics.navigation()
            update {
                selectedID = openedCircuitID
                timelinePosition = nil
                isExpanded = false
            }
        } else if detailPage != .results {
            moveDetailPage(by: -1)
        } else {
            HomeHaptics.navigation()
            back()
        }
    }

    private func changeDetailPage(_ value: DragGesture.Value) {
        let distance = value.translation.width
        guard abs(distance) >= 44, abs(distance) > abs(value.translation.height) * 1.5 else { return }
        moveDetailPage(by: distance < 0 ? 1 : -1)
    }

    private func moveDetailPage(by step: Int) {
        guard let next = HomeCircuitDetailPage(rawValue: detailPage.rawValue + step) else { return }
        selectDetailPage(next)
    }

    private func selectDetailPage(_ next: HomeCircuitDetailPage) {
        guard !isExpanded, detailPage != next else { return }
        HomeHaptics.tick()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.26)) {
            departingPage = reduceMotion ? nil : detailPage
            detailPage = next
            detailPageMotionID += 1
        }
    }

    private func openCircuit(_ id: FormuliveHomeCircuit.ID) {
        HomeHaptics.navigation()
        update {
            selectedID = id
            openedCircuitID = id
            timelinePosition = nil
            isExpanded = false
        }
    }

    private func loadCircuits() async {
        guard suppliedCircuits == nil else { return }
        let requestedSeason = season
        let cache = HomeCircuitCatalogCache.shared
        showsLoadingIndicator = false
        isLoading = true
        loadError = nil
        defer {
            if !Task.isCancelled, season == requestedSeason { isLoading = false }
        }

        let cached = await cache.read(season: requestedSeason, serverURL: serverURL)
        guard !Task.isCancelled, season == requestedSeason else { return }
        if let cached, loadedCircuits.isEmpty {
            loadedCircuits = cached
        }

        do {
            let result = try await FormuliveFIACatalog.load(season: requestedSeason, serverURL: serverURL)
            try Task.checkCancellation()
            guard season == requestedSeason, !result.isEmpty else { return }
            if loadedCircuits != result {
                loadedCircuits = result
            }
            if cached != result {
                await cache.write(result, season: requestedSeason, serverURL: serverURL)
            }
        } catch {
            if !Task.isCancelled, season == requestedSeason, loadedCircuits.isEmpty {
                loadError = error.localizedDescription
            }
        }
    }

    private func preview(_ circuit: FormuliveHomeCircuit, compact: Bool = false) -> some View {
        circuitCard(circuit, emphasis: 1, compact: compact)
            .background(.black, in: RoundedRectangle(cornerRadius: compact ? 18 : 26))
            .accessibilityElement(children: .combine)
    }

    private func circuitCard(_ circuit: FormuliveHomeCircuit, emphasis: CGFloat, compact: Bool = false) -> some View {
        let focus = emphasis * emphasis * (3 - 2 * emphasis)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: compact ? 2 : 4) {
                Text(circuit.title)
                    .font(.system(size: circuitTitleSize * (compact ? 0.94 : 1 + 0.22 * focus), weight: .medium))
                    .lineLimit(2)
                if let date = circuit.dateLabel {
                    Text(date)
                        .font(.system(size: circuitDateSize * (compact ? 0.9 : 1 + 0.12 * focus)))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            circuitOutline(circuit, lineWidth: 2 + focus)
                .frame(width: compact ? 58 : 62 + 48 * emphasis, height: compact ? 46 : 38 + 58 * emphasis)
                .accessibilityHidden(true)
        }
        .foregroundStyle(circuit.hasData ? Color.primary : Color.secondary)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: compact ? previewHeight / 2 : 66 + 60 * emphasis)
        .modifier(HomeGlass(radius: compact ? 18 : 16 + 10 * emphasis))
        .contentShape(Rectangle())
    }

    private func circuitOutline(_ circuit: FormuliveHomeCircuit, lineWidth: CGFloat) -> some View {
        let outline = CircuitOutline(points: circuit.points)
        let stroke = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        let code = circuit.hasData ? circuit.countryCode : nil
        return ZStack {
            if let code {
                GeometryReader { geometry in
                    let area = CGRect(origin: .zero, size: geometry.size)
                    if let bands = flagBands(for: code) {
                        let bounds = outline.path(in: area).boundingRect.insetBy(
                            dx: -lineWidth / 2, dy: -lineWidth / 2)
                        if !bounds.isNull, bounds.width > 0, bounds.height > 0 {
                            let layout = bands.vertical ? AnyLayout(HStackLayout(spacing: 0))
                                : AnyLayout(VStackLayout(spacing: 0))
                            layout {
                                ForEach(bands.colors.indices, id: \.self) { index in
                                    Rectangle().fill(bands.colors[index])
                                }
                            }
                            .frame(width: bounds.width, height: bounds.height)
                            .position(x: bounds.midX, y: bounds.midY)
                        }
                    } else if let flag = flagSymbol(for: code) {
                        ZStack {
                            if code == "CN" { Color(red: 0.87, green: 0.16, blue: 0.06) }
                            Text(flag)
                                .font(.system(size: max(geometry.size.width * 1.2, geometry.size.height * 1.9)))
                                .fixedSize()
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                    }
                }
                .mask { outline.stroke(.white, style: stroke) }
            } else {
                outline.stroke(circuit.hasData ? Color.cyan : Color.gray, style: stroke)
            }
        }
    }

    private func flagBands(for code: String) -> (vertical: Bool, colors: [Color])? {
        let red = Color(red: 0.82, green: 0.03, blue: 0.10)
        let blue = Color(red: 0, green: 0.17, blue: 0.62)
        let green = Color(red: 0, green: 0.51, blue: 0.22)
        let gold = Color(red: 1, green: 0.82, blue: 0)
        switch code.uppercased() {
        case "IT": return (true, [green, .white, red])
        case "FR": return (true, [blue, .white, red])
        case "BE": return (true, [.black, gold, red])
        case "DE": return (false, [.black, red, gold])
        case "NL": return (false, [red, .white, blue])
        case "AT": return (false, [red, .white, red])
        case "HU": return (false, [red, .white, green])
        case "MC", "ID": return (false, [red, .white])
        case "PL": return (false, [.white, red])
        default: return nil
        }
    }

    private func flagSymbol(for code: String) -> String? {
        let letters = Array(code.uppercased().unicodeScalars)
        guard letters.count == 2, letters.allSatisfy({ (65...90).contains($0.value) }) else { return nil }
        return letters.compactMap { UnicodeScalar($0.value + 127397) }.map { String($0) }.joined()
    }

    private var circuitList: some View {
        let pitch = HomeCircuitListSnap.pitch
        let position = min(max(0, listPosition), CGFloat(max(0, circuits.count - 1)))
        let fade = HomeListTopFade(displayScale: displayScale, available: listTopY)

        return GeometryReader { geometry in
            ScrollViewReader { scrollProxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(circuits.enumerated()), id: \.element.id) { index, circuit in
                            let distance = CGFloat(index) - position
                            let emphasis = max(0, 1 - abs(distance))
                            let delay = Double(min(8, max(0, index - selectedIndex))) * 0.045
                            let isReturningCard = circuit.id == openedCircuitID
                                && index == selectedIndex && !rowsVisible && !reduceMotion
                            let cardWidth = isReturningCard
                                ? max(1, geometry.size.width - timelineWidth - 8) : geometry.size.width
                            Button {
                                openCircuit(circuit.id)
                            } label: {
                                circuitCard(circuit, emphasis: emphasis)
                                    .frame(width: cardWidth)
                                    .matchedGeometryEffect(id: circuit.id, in: circuitZoom)
                                    .opacity(isReturningCard ? 0.58 : (rowsVisible || reduceMotion
                                        ? Double(0.78 + 0.22 * emphasis) : 0))
                                    .offset(y: rowsVisible || reduceMotion || isReturningCard ? 0 : 58)
                                    .animation(reduceMotion ? nil : .easeOut(duration: 0.38)
                                        .delay(delay), value: rowsVisible)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                            .buttonStyle(.plain)
                            .modifier(fade)
                            .id(circuit.id)
                        }
                    }
                    .padding(.bottom, max(24, geometry.size.height - fade.overlap - previewHeight))
                }
                .contentMargins(.top, fade.overlap, for: .scrollContent)
                .coordinateSpace(name: HomeListTopFade.space)
                .mask(alignment: .top) { fade.visibilityMask }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(HomeCircuitListSnap(count: circuits.count))
                .onScrollGeometryChange(for: CGFloat.self) {
                    ($0.contentOffset.y + $0.contentInsets.top) / pitch
                } action: { _, value in
                    listPosition = value
                    guard rowsVisible, !circuits.isEmpty else { return }
                    let index = min(max(0, Int(value.rounded())), circuits.count - 1)
                    selectedID = circuits[index].id
                }
                .task(id: circuits.map(\.id)) {
                    rowsVisible = false
                    if let selectedID {
                        listPosition = CGFloat(selectedIndex)
                        scrollProxy.scrollTo(selectedID, anchor: .top)
                    }
                    // Let the loaded rows commit their initial hidden state.
                    do { try await Task.sleep(for: .milliseconds(65)) }
                    catch { return }
                    guard !Task.isCancelled else { return }
                    rowsVisible = true
                }
            }
        }
        .padding(.top, -fade.overlap)
    }

    private var displayedCircuit: FormuliveHomeCircuit? {
        let index = timelinePosition.map { Int($0.rounded()) } ?? selectedIndex
        return circuits.indices.contains(index) ? circuits[index] : nil
    }

    private func movePreviewIfNeeded(previousID: String?) {
        guard !isExpanded, !reduceMotion, previewMotion == nil,
              let next = displayedCircuit,
              let from = circuits.firstIndex(where: { $0.id == (settledPreviewID ?? previousID) }),
              let to = circuits.firstIndex(where: { $0.id == next.id }), from != to else { return }
        previewTravel = 0
        let speedMultiplier = max(1, timelineSpeed / 2)
        let duration = max(0.12, 0.32 / speedMultiplier)
        previewMotion = PreviewMotion(from: circuits[from], to: next, forward: to > from,
                                      duration: duration)
    }

    @ViewBuilder
    private func scrollingPreview(_ circuit: FormuliveHomeCircuit) -> some View {
        if let motion = previewMotion {
            let fadeHeight: CGFloat = 80
            let travel = previewTravel
            let outgoingDistance = detailPreviewHeight + fadeHeight
            ZStack(alignment: .top) {
                if motion.forward {
                    preview(motion.to, compact: detailPage.usesCompactPreview)
                        .scaleEffect(0.85 + 0.15 * travel)
                        .opacity(Double(travel))
                    preview(motion.from, compact: detailPage.usesCompactPreview)
                        .offset(y: -travel * outgoingDistance)
                        .opacity(Double(1 - travel))
                } else {
                    preview(motion.from, compact: detailPage.usesCompactPreview)
                        .scaleEffect(1 - 0.15 * travel)
                        .opacity(Double(1 - travel))
                    preview(motion.to, compact: detailPage.usesCompactPreview)
                        .offset(y: -(1 - travel) * outgoingDistance)
                        .opacity(Double(travel))
                }
            }
            .frame(height: detailPreviewHeight)
            .frame(height: detailPreviewHeight + fadeHeight, alignment: .bottom)
            .mask(alignment: .bottom) {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                        .frame(height: fadeHeight)
                    Color.white.frame(height: detailPreviewHeight)
                }
            }
            .padding(.top, -fadeHeight)
            .accessibilityHidden(true)
        } else {
            preview(circuit, compact: detailPage.usesCompactPreview)
                .matchedGeometryEffect(id: circuit.id, in: circuitZoom)
        }
    }

    private func updateTimelinePosition(_ position: CGFloat?) {
        guard let position else {
            timelinePosition = nil
            timelineSampleTime = nil
            timelineSpeed = 0
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let previous = timelinePosition, let time = timelineSampleTime, now - time >= 0.004 {
            let speed = Double(abs(position - previous)) / (now - time)
            timelineSpeed = 0.35 * timelineSpeed + 0.65 * speed
        }
        timelineSampleTime = now
        timelinePosition = position
    }

    private var timeline: some View {
        HomeCircuitTimeline(
            events: circuits,
            selection: Binding(
                get: { selectedID ?? circuits.first?.id },
                set: { id in
                    guard !isExpanded, let id else { return }
                    selectedID = id
                    openedCircuitID = id
                }
            ),
            restingHeight: detailPreviewHeight,
            onScrollPositionChanged: { position in
                guard !isExpanded else { return }
                updateTimelinePosition(position)
            },
            onTap: {
                if let circuit = displayedCircuit,
                   let index = circuits.firstIndex(where: { $0.id == circuit.id }) {
                    HomeHaptics.navigation()
                    // Insert the list at its initial narrow width. Its row animation
                    // starts after layout, independently of the page's geometry match.
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        rowsVisible = false
                        openedCircuitID = circuit.id
                        selectedID = circuit.id
                        listPosition = CGFloat(index)
                        updateTimelinePosition(nil)
                        isExpanded = true
                    }
                }
            }
        )
        .frame(width: timelineWidth)
    }

    private func update(_ action: () -> Void) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.86), action)
    }
}

private struct CircuitOutline: Shape {
    let points: [CGPoint]

    func path(in rect: CGRect) -> Path {
        let valid = points.filter { $0.x.isFinite && $0.y.isFinite }
        guard let first = valid.first, valid.count > 1 else { return Path() }
        let minX = valid.map(\.x).min() ?? first.x
        let maxX = valid.map(\.x).max() ?? first.x
        let minY = valid.map(\.y).min() ?? first.y
        let maxY = valid.map(\.y).max() ?? first.y
        let bounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let area = rect.insetBy(dx: 4, dy: 4)
        let scale = min(area.width / max(bounds.width, .ulpOfOne),
                        area.height / max(bounds.height, .ulpOfOne))
        func project(_ point: CGPoint) -> CGPoint {
            CGPoint(x: area.midX + (point.x - bounds.midX) * scale,
                    y: area.midY + (point.y - bounds.midY) * scale)
        }
        return Path { path in
            path.move(to: project(first))
            for point in valid.dropFirst() { path.addLine(to: project(point)) }
            path.closeSubpath()
        }
    }
}

private actor HomeCircuitCatalogCache {
    static let shared = HomeCircuitCatalogCache()

    func read(season: Int, serverURL: URL) -> [FormuliveHomeCircuit]? {
        guard let file = fileURL(season: season, serverURL: serverURL),
              let data = try? Data(contentsOf: file),
              let circuits = try? JSONDecoder().decode([FormuliveHomeCircuit].self, from: data),
              !circuits.isEmpty else { return nil }
        return circuits
    }

    func write(_ circuits: [FormuliveHomeCircuit], season: Int, serverURL: URL) {
        guard !Task.isCancelled, !circuits.isEmpty,
              let file = fileURL(season: season, serverURL: serverURL) else { return }
        do {
            let data = try JSONEncoder().encode(circuits)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            // The current list remains usable when local storage is unavailable.
        }
    }

    private func fileURL(season: Int, serverURL: URL) -> URL? {
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let serverKey = SHA256.hash(data: Data(serverURL.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return directory?.appendingPathComponent("FormuliveCircuitCatalog-v1", isDirectory: true)
            .appendingPathComponent("\(serverKey)-\(season).json")
    }
}

private enum FormuliveFIACatalog {
    static func load(season: Int, serverURL: URL) async throws -> [FormuliveHomeCircuit] {
        let url = serverURL.appendingPathComponent("v1/fia/resource/\(season)/fia_circuits.json")
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 {
            return try await loadDocumentCircuits(season: season, serverURL: serverURL)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CatalogError.http(http.statusCode)
        }
        let root = try JSONSerialization.jsonObject(with: data)
        let payload = (root as? [String: Any])?["circuits"] ?? root
        let entries: [(String?, [String: Any])]
        if let list = payload as? [[String: Any]] {
            entries = list.map { (nil, $0) }
        } else if let keyed = payload as? [String: [String: Any]] {
            entries = keyed.keys.sorted().compactMap { key in keyed[key].map { (key, $0) } }
        } else {
            return try await loadDocumentCircuits(season: season, serverURL: serverURL)
        }
        var seen = Set<String>()
        let decoded = entries.compactMap { (key, entry) -> (round: Int?, meeting: Int?, circuit: FormuliveHomeCircuit)? in
            let metadata = entry["metadata"] as? [String: Any] ?? [:]
            let event = string(metadata, "event")
            let circuitName = string(metadata, "circuit")
            let fiaID = event.map { "\(season)|\($0)|\(circuitName ?? "")" }
            let id = fiaID ?? string(entry, "slug", "circuit_slug", "folder", "id", "name") ?? key
            guard let id, !id.isEmpty, seen.insert(id).inserted else { return nil }
            let title = event?.capitalized
                ?? string(entry, "meeting_name", "grand_prix", "name", "circuit_name", "title")
                ?? titleFromFolder(id)
            let subtitle = circuitName ?? string(entry, "location", "city", "country") ?? ""
            let code = string(metadata, "circuit_short_name")
                ?? string(entry, "short_code", "circuit_short_name", "code")
                ?? String(title.prefix(3)).uppercased()
            let track = entry["track"] as? [String: Any]
            let outline = points(entry["points"] ?? entry["centerline"] ?? entry["track"]
                ?? entry["centreline"])
            let geometry = splinePoints(track?["spline"])
            let fallback = outline.isEmpty ? points(track?["points"] ?? track?["coordinates"]) : outline
            let round = (entry["round"] as? Int) ?? (entry["round"] as? String).flatMap(Int.init)
            let info = [
                ("round", "Manche", string(entry, "round")),
                ("country", "Pays", string(entry, "country")),
                ("date", "Date", string(entry, "date", "date_start")),
            ].compactMap { id, label, value in
                value.map { FormuliveHomeCircuit.Information(id: id, label: label, value: $0) }
            }
            return (round, metadata["meeting_key"] as? Int, FormuliveHomeCircuit(id: id, title: title, subtitle: subtitle,
                                               shortCode: code, points: geometry.isEmpty ? fallback : geometry,
                                               information: info,
                                               startsAt: string(entry, "date_start", "date").flatMap(archiveDate),
                                               countryCode: countryCode(for: string(metadata, "country_name", "country")
                                                   ?? string(entry, "country_name", "country") ?? title)
                                                   ?? countryCode(for: subtitle),
                                               fiaDocumentFolder: (entry["source"] as? [String: Any])
                                                   .flatMap { string($0, "grandPrixFolder", "grand_prix_folder") }))
        }
        if decoded.isEmpty {
            return try await loadDocumentCircuits(season: season, serverURL: serverURL)
        }
        let calendar = await meetingCalendar(season: season, serverURL: serverURL)
        let dated = decoded.map { item in
            addingDates(to: item.circuit, key: item.meeting, calendar: calendar)
        }
        let rounds = decoded.compactMap { $0.round }
        if rounds.count == decoded.count {
            return decoded.indices.sorted {
                rounds[$0] == rounds[$1] ? $0 < $1 : rounds[$0] < rounds[$1]
            }.map { dated[$0] }
        }
        return chronological(dated)
    }

    nonisolated private struct Meeting: Decodable, Sendable {
        let meeting_key: Int
        let meeting_name: String
        let circuit_short_name: String?
        let location: String?
        let country_name: String?
        let date_start: String
    }

    nonisolated private struct Session: Decodable, Sendable {
        let meeting_key: Int
        let date_start: String
        let date_end: String?
    }

    private struct MeetingCalendar {
        let meetings: [Meeting]
        let sessions: [Int: [Session]]
    }

    private static func meetingCalendar(season: Int, serverURL: URL) async -> MeetingCalendar {
        async let meetings = archiveRows(Meeting.self, route: "meetings", season: season, serverURL: serverURL)
        async let sessions = archiveRows(Session.self, route: "sessions", season: season, serverURL: serverURL)
        let (meetingRows, sessionRows) = await (meetings, sessions)
        let groupedSessions = Dictionary(grouping: sessionRows) { session in
            session.meeting_key
        }
        return MeetingCalendar(meetings: meetingRows, sessions: groupedSessions)
    }

    private static func archiveRows<Row: Decodable & Sendable>(
        _ row: Row.Type, route: String, season: Int, serverURL: URL
    ) async -> [Row] {
        let endpoint = serverURL.appendingPathComponent("v1/" + route)
        guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return [] }
        parts.queryItems = [URLQueryItem(name: "year", value: String(season))]
        guard let url = parts.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else { return [] }
        return (try? JSONDecoder().decode([Row].self, from: data)) ?? []
    }

    private static func addingDates(
        to circuit: FormuliveHomeCircuit, key: Int?, calendar: MeetingCalendar
    ) -> FormuliveHomeCircuit {
        guard let meeting = matchingMeeting(for: circuit, key: key, in: calendar.meetings) else { return circuit }
        let sessions = calendar.sessions[meeting.meeting_key] ?? []
        var dated = circuit
        dated.startsAt = sessions.compactMap { archiveDate($0.date_start) }.min() ?? archiveDate(meeting.date_start)
        dated.endsAt = sessions.compactMap { archiveDate($0.date_end ?? $0.date_start) }.max()
        if let name = meeting.country_name {
            dated.countryCode = countryCode(for: name) ?? dated.countryCode
        }
        return dated
    }

    private static func countryCode(for name: String) -> String? {
        let key = calendarKey(name)
        let aliases = ["greatbritain": "GB", "unitedkingdom": "GB", "uk": "GB",
                       "unitedstatesofamerica": "US", "usa": "US", "uae": "AE",
                       "austin": "US", "mexicocity": "MX", "mexican": "MX",
                       "china": "CN", "chinese": "CN", "shanghai": "CN",
                       "mainlandchina": "CN", "chinamainland": "CN", "peoplesrepublicofchina": "CN"]
        if let code = aliases[key] { return code }
        let locale = Locale(identifier: "en_US_POSIX")
        return Locale.Region.isoRegions.first {
            calendarKey(locale.localizedString(forRegionCode: $0.identifier) ?? "") == key
        }?.identifier
    }

    private static func archiveDate(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
            ?? (try? Date.ISO8601FormatStyle().year().month().day().parse(value))
    }

    private static func chronological(_ circuits: [FormuliveHomeCircuit]) -> [FormuliveHomeCircuit] {
        circuits.enumerated().sorted {
            let left = $0.element.startsAt ?? .distantFuture
            let right = $1.element.startsAt ?? .distantFuture
            return left == right ? $0.offset < $1.offset : left < right
        }.map { $0.element }
    }

    private static func matchingMeeting(for circuit: FormuliveHomeCircuit, key: Int?, in meetings: [Meeting]) -> Meeting? {
        if let key, let match = meetings.first(where: { $0.meeting_key == key }) {
            return match
        }
        let title = calendarKey(circuit.title)
        let venue = calendarKey(circuit.subtitle)
        return meetings.first {
            calendarKey($0.meeting_name) == title ||
            (!venue.isEmpty && [calendarKey($0.circuit_short_name ?? ""), calendarKey($0.location ?? "")].contains(venue))
        }
    }

    private static func calendarKey(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "grand prix", with: "")
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func loadDocumentCircuits(
        season: Int, serverURL: URL
    ) async throws -> [FormuliveHomeCircuit] {
        let endpoint = serverURL.appendingPathComponent("v1/fia/documents")
        guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        parts.queryItems = [URLQueryItem(name: "year", value: String(season))]
        guard let url = parts.url else { throw URLError(.badURL) }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw CatalogError.http(http.statusCode) }
        let circuits = try JSONDecoder().decode(HomeFIADecisions.SeasonManifest.self, from: data).circuits.map { folder in
            let title = titleFromFolder(folder)
            return FormuliveHomeCircuit(id: folder, title: title, subtitle: "",
                                        shortCode: String(title.prefix(3)).uppercased(), points: [],
                                        fiaDocumentFolder: folder)
        }
        let calendar = await meetingCalendar(season: season, serverURL: serverURL)
        return chronological(circuits.map { addingDates(to: $0, key: nil, calendar: calendar) })
    }

    private static func titleFromFolder(_ folder: String) -> String {
        folder.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private static func string(_ object: [String: Any], _ keys: String...) -> String? {
        for key in keys {
            if let value = object[key] as? String, !value.isEmpty { return value }
            if let value = object[key] as? Int { return String(value) }
        }
        return nil
    }

    private static func splinePoints(_ value: Any?) -> [CGPoint] {
        guard let object = value as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: object),
              let spline = try? JSONDecoder().decode(CircuitSpline.self, from: data),
              (1...8).contains(spline.degree),
              spline.controlX.count == spline.controlY.count,
              spline.controlX.count > spline.degree,
              spline.knots.count == spline.controlX.count + spline.degree + 1,
              spline.knots[spline.degree] < spline.knots[spline.controlX.count] else {
            return []
        }
        return BSplineEvaluator.sample(spline: spline, samples: 360)
    }

    private static func points(_ value: Any?) -> [CGPoint] {
        let samples: [Any]
        if let list = value as? [Any] {
            samples = list
        } else if let geometry = value as? [String: Any],
                  let list = (geometry["points"] ?? geometry["coordinates"]) as? [Any] {
            samples = list
        } else {
            return []
        }
        return samples.compactMap { sample in
            if let pair = sample as? [Double], pair.count >= 2 {
                return CGPoint(x: pair[0], y: pair[1])
            }
            if let point = sample as? [String: Double],
               let x = point["x"], let y = point["y"] {
                return CGPoint(x: x, y: y)
            }
            return nil
        }
    }

    private enum CatalogError: LocalizedError {
        case http(Int)
        var errorDescription: String? {
            switch self {
            case .http(let status): return "Le serveur FIA a répondu avec le statut HTTP \(status)."
            }
        }
    }
}


// MARK: - Frise des circuits
// Adaptée de la frise TechnicalView, avec la sélection locale des circuits.
nonisolated private enum HomeCircuitTimelineMetrics {
    static let tickPitch: CGFloat = 12
    static let minorBarsBetweenEvents = 5
    static let waveRadius: CGFloat = 64
    static var eventPitch: CGFloat { tickPitch * CGFloat(minorBarsBetweenEvents + 1) }
}

nonisolated private struct HomeCircuitTimelineSnap: ScrollTargetBehavior {
    let count: Int
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let pitch = HomeCircuitTimelineMetrics.eventPitch
        target.rect.origin.y = min(CGFloat(max(0, count - 1)) * pitch,
                                   max(0, (target.rect.origin.y / pitch).rounded() * pitch))
    }
}
nonisolated private struct HomeCircuitTimelineTouchTarget: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.midY - 22, width: rect.width, height: 44))
    }
}
nonisolated private struct HomeCircuitTimelineInteractionArea: Shape {
    let height: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(rect.height, height)))
    }
}
@MainActor private struct HomeCircuitTimeline: View {
    let events: [FormuliveHomeCircuit]
    @Binding var selection: String?
    let restingHeight: CGFloat
    let onScrollPositionChanged: (CGFloat?) -> Void
    let onTap: () -> Void

    @State private var scrollOffset: CGFloat = 0
    @State private var userScrolling = false
    @State private var isCondensed = true
    @State private var collapseTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var scrollPosition: CGFloat {
        min(CGFloat(max(0, events.count - 1)),
            max(0, scrollOffset / HomeCircuitTimelineMetrics.eventPitch))
    }

    private var previewIndex: Int { Int(scrollPosition.rounded()) }

    private var previewID: String? {
        if userScrolling, events.indices.contains(previewIndex) { return events[previewIndex].id }
        return selection
    }

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            let restingHeight = min(height, self.restingHeight)
            let focusY = restingHeight / 2
            let halfTick = HomeCircuitTimelineMetrics.tickPitch / 2
            let anchor = UnitPoint(x: 0, y: max(0, min(1, (focusY - halfTick) / max(1, height - halfTick * 2))))
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: max(0, focusY - halfTick))
                        ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                            entry(event, focusY: focusY, onSelect: onTap)
                                .id(event.id)
                            if index < events.count - 1 {
                                ForEach(0..<HomeCircuitTimelineMetrics.minorBarsBetweenEvents, id: \.self) { _ in
                                    tick(major: false, focusY: focusY)
                                        .frame(height: HomeCircuitTimelineMetrics.tickPitch)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        Color.clear.frame(height: max(0, height - focusY - halfTick))
                    }
                }
                .frame(width: 44)
                .contentShape(HomeCircuitTimelineInteractionArea(
                    height: isCondensed ? restingHeight : height
                ))
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(HomeCircuitTimelineSnap(count: events.count))
                .coordinateSpace(name: "home-circuit-timeline-wave")
                .onScrollGeometryChange(for: CGFloat.self) {
                    $0.contentOffset.y + $0.contentInsets.top
                } action: { _, value in
                    let previous = previewIndex
                    scrollOffset = value
                    if userScrolling {
                        if previewIndex != previous { HomeHaptics.tick() }
                        onScrollPositionChanged(scrollPosition)
                    }
                }
                .onScrollPhaseChange { _, phase in
                    let dragging = phase == .tracking || phase == .interacting
                    if dragging, !userScrolling {
                        userScrolling = true
                        onScrollPositionChanged(scrollPosition)
                        collapseTask?.cancel()
                        collapseTask = nil
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { isCondensed = false }
                    }
                    if phase == .idle, userScrolling {
                        userScrolling = false
                        if events.indices.contains(previewIndex) { selection = events[previewIndex].id }
                        onScrollPositionChanged(nil)
                    }
                    if phase == .decelerating || phase == .idle { scheduleCollapse() }
                }
                .task(id: events.map(\.id)) {
                    guard let selection else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    if let index = events.firstIndex(where: { $0.id == selection }) {
                        scrollOffset = CGFloat(index) * HomeCircuitTimelineMetrics.eventPitch
                    }
                    proxy.scrollTo(selection, anchor: anchor)
                }
                .onChange(of: selection) { _, id in
                    guard let id, !userScrolling else { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                        proxy.scrollTo(id, anchor: anchor)
                    }
                }
                .onChange(of: height) {
                    if let selection, !userScrolling { proxy.scrollTo(selection, anchor: anchor) }
                }
            }
            .frame(width: geometry.size.width, alignment: .leading)
            .overlay(alignment: .topLeading) {
                labels(focusY: focusY, height: height, width: geometry.size.width)
                    .allowsHitTesting(false)
            }
            .mask {
                let feather = min(0.2, 12 / max(1, height))
                LinearGradient(stops: [.init(color: .clear, location: 0),
                    .init(color: .white, location: feather), .init(color: .white, location: 1 - feather),
                    .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
            }
            .mask {
                let reach = HomeCircuitTimelineMetrics.eventPitch + HomeCircuitTimelineMetrics.tickPitch * 1.5
                let feather = HomeCircuitTimelineMetrics.tickPitch * 1.5 / (reach * 2)
                ZStack {
                    Color.white.opacity(isCondensed ? 0 : 1)
                    LinearGradient(stops: [.init(color: .clear, location: 0),
                        .init(color: .white, location: feather),
                        .init(color: .white, location: 1 - feather),
                        .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                        .frame(height: reach * 2)
                        .position(x: geometry.size.width / 2, y: focusY)
                        .opacity(isCondensed ? 1 : 0)
                }
            }
            .mask(alignment: .top) {
                Rectangle()
                    .frame(height: isCondensed ? restingHeight : height)
            }
        }
        .onDisappear {
            collapseTask?.cancel()
            onScrollPositionChanged(nil)
        }
        .accessibilityLabel(Text("Frise des Grands Prix"))
        .accessibilityAdjustableAction { direction in
            guard !events.isEmpty else { return }
            let current = events.firstIndex { $0.id == selection } ?? 0
            let next = min(events.count - 1, max(0, current + (direction == .increment ? 1 : -1)))
            selection = events[next].id
        }
    }

    private func scheduleCollapse() {
        guard collapseTask == nil, !isCondensed else { return }
        collapseTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { isCondensed = true }
            collapseTask = nil
        }
    }

    private func tick(major: Bool, focusY: CGFloat) -> some View {
        return Capsule().fill(major ? Color.white : Color.white.opacity(0.48))
            .frame(width: major ? 17 : 10, height: major ? 2 : 1)
            .visualEffect { content, proxy in
                let distance = abs(proxy.frame(in: .named("home-circuit-timeline-wave")).midY - focusY)
                let normalized = min(1, distance / HomeCircuitTimelineMetrics.waveRadius)
                let wave = pow(cos(normalized * .pi / 2), 2)
                return content.scaleEffect(x: 1 + wave * (major ? 1.35 : 1.8), y: 1, anchor: .leading)
                    .opacity(Double(0.42 + wave * 0.58))
            }
    }
    private func labels(focusY: CGFloat, height: CGFloat, width: CGFloat) -> some View {
        return ZStack(alignment: .topLeading) {
            ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                let y = focusY + CGFloat(index) * HomeCircuitTimelineMetrics.eventPitch - scrollOffset
                let selected = previewID == event.id
                if y > -24 && y < height + 24 {
                    Text(String(event.shortCode.filter { $0.isLetter }.prefix(3)).uppercased())
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .tracking(0.7)
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .frame(width: max(1, width - 44), height: 24, alignment: .leading)
                    .position(x: 44 + max(1, width - 44) / 2, y: y)
                    .opacity(isCondensed && !selected ? 0 : 1)
                    .accessibilityHidden(true)
                }
            }
        }
    }
    private func entry(_ event: FormuliveHomeCircuit, focusY: CGFloat,
                       onSelect: @escaping () -> Void) -> some View {
        let selected = previewID == event.id
        let date = event.startsAt
        return Button(action: onSelect) {
            tick(major: true, focusY: focusY)
                .frame(width: 44, alignment: .leading)
            .frame(height: HomeCircuitTimelineMetrics.tickPitch)
            .contentShape(HomeCircuitTimelineTouchTarget())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(event.title)
        .accessibilityValue((selected ? "Sélectionné. " : "")
                            + (date?.formatted(.dateTime.day().month(.abbreviated).year()) ?? ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

nonisolated private enum HomeFIADecisions {
    enum Category: String, CaseIterable, Sendable {
        case rulings = "Décisions et infractions"
        case deletedLaps = "Tours supprimés"
        case procedures = "Procédures et parc fermé"
    }

    enum Outcome: String {
        case information = "Information"
        case summons = "Convocation"
        case infringement = "Infraction"
        case noPenalty = "Sans pénalité"
        case driverPenalty = "Pénalité pilote"
        case driverFine = "Amende pilote"
        case teamPenalty = "Pénalité écurie"

        var color: Color {
            switch self {
            case .information: .white
            case .summons: Color(red: 0.83, green: 0.66, blue: 0.12)
            case .infringement: Color(red: 0.87, green: 0.44, blue: 0.13)
            case .noPenalty: Color(red: 0.20, green: 0.68, blue: 0.32)
            case .driverPenalty: Color(red: 0.86, green: 0.24, blue: 0.28)
            case .driverFine, .teamPenalty: Color(red: 0.65, green: 0.34, blue: 0.85)
            }
        }
    }

    enum Session: String, CaseIterable, Sendable {
        case preEvent = "Avant GP"
        case practice1 = "EL1"
        case practice2 = "EL2"
        case practice3 = "EL3"
        case sprintQualifying = "Qualifs sprint"
        case sprint = "Sprint"
        case qualifying = "Qualifs"
        case race = "Course"
        case unspecified = "Sans session"

        static func resolve(_ value: String?, filename: String) -> Self {
            let label = HomeFIADecisions.words(value ?? "")
            let source = HomeFIADecisions.words(filename).replacingOccurrences(
                of: #"^\d+ (decision|infringement|summons) "#, with: "", options: .regularExpression
            )
            let sessionPrefix = #"^(free practice [123]|practice [123]|fp[123]|sprint|qualifying|race) "#
            let filenameSession = source.range(of: sessionPrefix, options: .regularExpression) == nil ? "" : source
            for candidate in [label, filenameSession] where !candidate.isEmpty {
                let words = " " + candidate + " "
                if words.contains(" practice 1 ") || words.contains(" fp1 ") { return .practice1 }
                if words.contains(" practice 2 ") || words.contains(" fp2 ") { return .practice2 }
                if words.contains(" practice 3 ") || words.contains(" fp3 ") { return .practice3 }
                if words.contains(" sprint qualifying ") || words.contains(" sprint shootout ")
                    || words.contains(" sprint qualification ") { return .sprintQualifying }
                if words.contains(" sprint ") { return .sprint }
                if words.contains(" qualifying ") || words.contains(" qualification ") { return .qualifying }
                if words.contains(" race "), candidate == label || !words.contains(" race director ") {
                    return .race
                }
            }
            return .unspecified
        }
    }

    struct Document: Decodable, Identifiable, Sendable {
        struct Publication: Decodable, Sendable {
            let documentNumber: Int?
        }

        struct Payload: Decodable, Sendable {
            struct Entry: Decodable, Sendable {
                let carNumber: Int?
                let driver: String?
                let competitor: String?
                let driverAndCompetitor: String?
                let turn: Int?
                let timeOfDay: String?
                let timeOfDayLabel: String?
                let lapValue: String?
                let lapNumber: Int?
                let lapTime: String?

                var summary: String {
                    let name = driver ?? driverAndCompetitor ?? competitor
                    return [carNumber.map { "#\($0)" }, name, turn.map { "Virage \($0)" },
                            timeOfDay ?? timeOfDayLabel, lapValue]
                        .compactMap { $0 }.joined(separator: " · ")
                }
            }

            let title: String?
            let session: String?
            let drivers: [ChampionshipDriver]?
            let carNumber: Int?
            let driver: String?
            let competitor: String?
            let team: String?
            let relatedCarNumbers: [Int]?
            let carNumbers: [Int]?
            let summonsDocumentNumbers: [Int]?
            let fact: String?
            let infringement: String?
            let decision: String?
            let reason: String?
            let incidentTime: String?
            let hearingTime: String?
            let text: String?
            let report: String?
            let notes: [String]?
            let thresholdHeatIndexC: Double?
            let centrelineKm: Double?
            let entries: [Entry]?
        }

        let sourcePdf: String
        let kind: String
        let publication: Publication?
        let data: Payload

        var id: String { sourcePdf }
        var number: Int? {
            publication?.documentNumber ?? Int(sourcePdf.prefix(while: { $0.isASCII && $0.isNumber }))
        }

        var session: Session {
            switch kind {
            case "pirelli_preview", "heat_hazard", "power_unit_information": return .preEvent
            default: return Session.resolve(data.session, filename: sourcePdf)
            }
        }

        var category: Category? {
            switch kind {
            case "decision", "infringement", "summons": return .rulings
            case "deleted_lap_times": return .deletedLaps
            case "sc2_sc1_times", "permission_to_start", "parc_ferme",
                 "pirelli_preview", "heat_hazard", "power_unit_information": return .procedures
            default: return nil
            }
        }

        private var subject: String {
            (sourcePdf as NSString).deletingPathExtension
                .replacingOccurrences(
                    of: #"(?i)^\d+[_ -]+(?:decision|infringement|summons)[_ -]+(?:car[_ -]+\d+[_ -]+)?"#,
                    with: "", options: .regularExpression
                )
                .replacingOccurrences(of: #"[_ -]+(?:copie|copy)[_ -]+\d+$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "_", with: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " -"))
        }

        var title: String {
            if let title = data.title, !title.isEmpty { return restoringQualifyingPercentage(in: title) }
            switch kind {
            case "deleted_lap_times": return "Tours supprimés"
            case "sc2_sc1_times": return "Temps SC2–SC1"
            case "permission_to_start": return "Autorisation de prendre le départ"
            case "parc_ferme": return "Rapport de parc fermé"
            case "pirelli_preview": return "Notes pneumatiques Pirelli"
            case "heat_hazard": return "Déclaration de risque chaleur"
            case "power_unit_information": return "Informations sur les groupes propulseurs"
            default:
                return subject.isEmpty ? outcome.rawValue
                    : restoringQualifyingPercentage(in: subject.prefix(1).uppercased() + subject.dropFirst())
            }
        }

        private func restoringQualifyingPercentage(in title: String) -> String {
            title.replacingOccurrences(
                of: #"(?i)\b((?:within|of|the|over|exceeding)\s+107|107(?=\s+(?:rule|limit|threshold)\b))\b(?!\s*[%\d]|\.\d)"#,
                with: "$1%", options: .regularExpression
            )
        }

        var outcome: Outcome {
            if kind == "summons" { return .summons }
            if kind == "deleted_lap_times" { return .infringement }
            guard kind == "decision" || kind == "infringement" || kind == "sc2_sc1_times" else {
                return .information
            }

            let clauses = (data.decision ?? "").components(separatedBy: .newlines)
                .map(HomeFIADecisions.words)
            let noPenalty = #"^(?:the stewards (?:decide|determine) (?:that )?)?(?:no (?:further action|(?:(?:time|grid) )?penalt(?:y|ies)|breach|infringement)|take no further action)\b"#
            let positive = clauses.filter { $0.range(of: noPenalty, options: .regularExpression) == nil }
            let fine = #"\b(?:fine(?:d|s)?|financial penalty|monetary penalty)\b"#
            let driverName = HomeFIADecisions.words(data.driver ?? "")
            let driverRecipient = driverName.isEmpty
                ? #"\bdriver\b"#
                : #"\b(?:driver|"# + NSRegularExpression.escapedPattern(for: driverName) + #")\b"#
            let teamName = HomeFIADecisions.words(data.competitor ?? data.team ?? "")
            let teamRecipient = teamName.isEmpty
                ? #"\b(?:team|competitor|entrant)\b"#
                : #"\b(?:team|competitor|entrant|"# + NSRegularExpression.escapedPattern(for: teamName) + #")\b"#
            let recipientPattern = "(" + driverRecipient + ")|(?:" + teamRecipient + ")"
            let recipients = try? NSRegularExpression(pattern: recipientPattern)
            let directedFine = try? NSRegularExpression(
                pattern: #"^(?:(?:of )?(?:eur |usd |gbp )?\d+(?: \d+)*(?: euros?)? )?(?:imposed on|payable by|issued to|given to|on|to) (?:the )?(?:"#
                    + recipientPattern + ")"
            )
            let driverFineClauses = positive.filter { clause in
                guard let fineRange = clause.range(of: fine, options: .regularExpression) else { return false }
                let beforeFine = String(clause[..<fineRange.lowerBound])
                let afterFine = clause[fineRange.upperBound...].trimmingCharacters(in: .whitespaces)
                let recipient = directedFine?.firstMatch(in: afterFine, range: NSRange(afterFine.startIndex..., in: afterFine))
                    ?? recipients?.matches(in: beforeFine, range: NSRange(beforeFine.startIndex..., in: beforeFine)).last
                return recipient.map { $0.range(at: 1).location != NSNotFound } ?? false
            }
            let team = #"\b(?:fine(?:d|s)?|financial penalty|monetary penalty|(?:team|competitor|entrant) (?:is |will be )?(?:reprimand(?:ed)?|warn(?:ed)?|penali[sz]ed)|(?:reprimand|warning) (?:to|for) the (?:team|competitor|entrant)|(?:team|competitor|entrant) (?:warning|reprimand)|constructors? (?:championship )?points)\b"#
            let driver = #"\b(?:grid (?:positions?|places?|penalt(?:y|ies)|drop)|(?:second|seconds|time) penalt(?:y|ies)|penalty points?|drive through|stop and go|disqualif(?:ication|ied|y)|pit lane start|start .+ from (?:the )?pit lane|reprimand(?:ed)?|warn(?:ed|ing)?|suspended (?:race )?ban)\b"#
            if positive.contains(where: { $0.range(of: driver, options: .regularExpression) != nil
                && $0.range(of: team, options: .regularExpression) == nil }) { return .driverPenalty }
            if !driverFineClauses.isEmpty {
                return driverFineClauses.contains { $0.range(of: driver, options: .regularExpression) != nil }
                    ? .driverPenalty : .driverFine
            }
            if positive.contains(where: { $0.range(of: team, options: .regularExpression) != nil }) {
                return .teamPenalty
            }
            if clauses.count != positive.count { return .noPenalty }
            return kind == "decision" ? .information : .infringement
        }
    }

    struct CaseGroup: Identifiable {
        let document: Document
        let category: Category
        let summons: [Document]

        var id: String { document.id }
    }

    static func cases(_ documents: [Document]) -> [CaseGroup] {
        let summonsByNumber = Dictionary(grouping: documents.filter { $0.kind == "summons" }) { $0.number }
        var linkedIDs = Set<String>()
        let groups = documents.compactMap { document -> CaseGroup? in
            guard let category = document.category else { return nil }
            var seenNumbers = Set<Int>()
            let summons = (document.data.summonsDocumentNumbers ?? []).flatMap { number in
                guard category == .rulings, document.kind != "summons", seenNumbers.insert(number).inserted else { return [Document]() }
                return summonsByNumber[number] ?? []
            }
            linkedIDs.formUnion(summons.map(\.id))
            return CaseGroup(document: document, category: category, summons: summons)
        }
        return groups.filter { !linkedIDs.contains($0.id) }
    }

    struct Participants {
        private var namesByCar: [Int: Set<String>] = [:]
        private var teamsByCar: [Int: Set<String>] = [:]

        init(documents: [Document]) {
            for document in documents {
                let data = document.data
                if let car = data.carNumber {
                    if let driver = data.driver { namesByCar[car, default: []].insert(driver) }
                    if let team = data.competitor ?? data.team { teamsByCar[car, default: []].insert(team) }
                }
                for entry in data.entries ?? [] {
                    guard let car = entry.carNumber else { continue }
                    if let driver = entry.driver { namesByCar[car, default: []].insert(driver) }
                    if let team = entry.competitor { teamsByCar[car, default: []].insert(team) }
                }
            }
        }

        struct Line: Equatable {
            let driver: String
            let team: String
            let targeted: Bool
        }

        func lines(for document: Document) -> [Line] {
            let data = document.data
            var lines: [Line] = []
            var seenCars = Set<Int>()
            func add(_ car: Int?, driver: String?, team: String?, targeted: Bool) {
                if let car, !seenCars.insert(car).inserted { return }
                let names = car.flatMap { namesByCar[$0] }
                let knownName = names?.count == 1 ? names?.first : nil
                let teams = car.flatMap { teamsByCar[$0] }
                let knownTeam = teams?.count == 1 ? teams?.first : nil
                let person = [car.map { "#\($0)" }, driver ?? knownName]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                let line = Line(driver: person, team: team ?? knownTeam ?? "", targeted: targeted)
                if (!line.driver.isEmpty || !line.team.isEmpty), !lines.contains(line) {
                    lines.append(line)
                }
            }
            add(data.carNumber, driver: data.driver, team: data.competitor ?? data.team, targeted: true)
            for entry in data.entries ?? [] {
                add(entry.carNumber, driver: entry.driver ?? entry.driverAndCompetitor,
                    team: entry.competitor, targeted: document.kind == "deleted_lap_times")
            }
            for car in (data.relatedCarNumbers ?? []) + (data.carNumbers ?? []) {
                add(car, driver: nil, team: nil, targeted: false)
            }
            return lines
        }
    }

    struct SeasonManifest: Decodable, Sendable { let circuits: [String] }

    private struct CircuitManifest: Decodable {
        struct Resource: Decodable { let name: String }
        let resources: [Resource]
    }

    struct ChampionshipDriver: Decodable, Sendable {
        let position: Int
        let name: String
    }

    struct Result: Sendable {
        var documents: [Document] = []
        var championship: [ChampionshipDriver] = []
        var failures = 0
    }

    static func championshipPosition(for name: String?, in standings: [ChampionshipDriver]) -> Int? {
        guard let name else { return nil }
        let full = words(name)
        let parts = full.split(separator: " ")
        let abbreviated = parts.count > 1
            ? String(parts[0].prefix(1)) + " " + parts.dropFirst().joined(separator: " ") : full
        let matches = standings.filter { row in
            let listed = words(row.name)
            return listed == full || listed == abbreviated
        }
        if matches.count == 1 { return matches.first?.position }
        guard matches.isEmpty, let surname = parts.last else { return nil }
        let surnameMatches = standings.filter { words($0.name).split(separator: " ").last == surname }
        return surnameMatches.count == 1 ? surnameMatches.first?.position : nil
    }

    static func load(season: Int, serverURL: URL, title: String, folder: String?) async throws -> Result {
        let base = serverURL.appendingPathComponent("v1/fia/documents")
        let query = [URLQueryItem(name: "year", value: String(season))]
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase

        guard let manifest = try await request(base, query: query) else { return Result() }
        let folders = try decoder.decode(SeasonManifest.self, from: manifest).circuits
        guard let circuit = match(title: title, folder: folder, folders: folders) else { return Result() }
        let circuitQuery = query + [URLQueryItem(name: "circuit", value: circuit)]
        guard let listing = try await request(base, query: circuitQuery) else { return Result() }
        let resources = try decoder.decode(CircuitManifest.self, from: listing).resources
        let files = Set(resources.map { ($0.name as NSString).lastPathComponent }.filter { name in
            let label = words(name)
            return ["decision", "infringement", "summons", "parc ferme issues",
                    "pirelli preview", "heat hazard declaration", "power unit information",
                    "championship points", "championship classification"]
                .contains { label.contains($0) }
        }).sorted()

        var result = Result()
        var championshipDocumentNumber = -1
        for offset in stride(from: 0, to: files.count, by: 6) {
            try Task.checkCancellation()
            await withTaskGroup(of: Document?.self) { group in
                for file in files[offset..<min(offset + 6, files.count)] {
                    group.addTask {
                        let fileQuery = circuitQuery + [URLQueryItem(name: "file", value: file)]
                        guard let bytes = try? await request(base, query: fileQuery) else { return nil }
                        let decoder = JSONDecoder()
                        decoder.keyDecodingStrategy = .convertFromSnakeCase
                        return try? decoder.decode(Document.self, from: bytes)
                    }
                }
                for await document in group {
                    if let document {
                        if document.category != nil { result.documents.append(document) }
                        if document.kind.hasPrefix("championship"), let drivers = document.data.drivers,
                           !drivers.isEmpty, let number = document.number, number > championshipDocumentNumber {
                            result.championship = drivers
                            championshipDocumentNumber = number
                        }
                    } else {
                        result.failures += 1
                    }
                }
            }
        }
        try Task.checkCancellation()
        var seen = Set<String>()
        result.documents = result.documents.sorted {
            if ($0.number ?? 0) != ($1.number ?? 0) { return ($0.number ?? 0) > ($1.number ?? 0) }
            return $0.sourcePdf < $1.sourcePdf
        }.filter { seen.insert($0.id).inserted }
        return result
    }

    static func latestDriverStandings(season: Int, serverURL: URL, title: String) async throws -> [ChampionshipDriver] {
        let endpoint = serverURL.appendingPathComponent("v1/fia/documents")
        let query = [URLQueryItem(name: "year", value: String(season))]
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let bytes = try await request(endpoint, query: query) else { return [] }
        let folders = try decoder.decode(SeasonManifest.self, from: bytes).circuits
        guard let circuit = match(title: title, folder: nil, folders: folders) else { return [] }
        let circuitQuery = query + [URLQueryItem(name: "circuit", value: circuit)]
        guard let listing = try await request(endpoint, query: circuitQuery) else { return [] }
        let resources = try decoder.decode(CircuitManifest.self, from: listing).resources
        let files = Set(resources.map { ($0.name as NSString).lastPathComponent }).filter { name in
            let label = words(name)
            return label.contains("championship points") || label.contains("championship classification")
        }.sorted {
            let left = Int($0.prefix(while: \.isNumber)) ?? 0
            let right = Int($1.prefix(while: \.isNumber)) ?? 0
            return left == right ? $0 > $1 : left > right
        }
        for file in files {
            try Task.checkCancellation()
            let fileQuery = circuitQuery + [URLQueryItem(name: "file", value: file)]
            if let bytes = try? await request(endpoint, query: fileQuery),
               let document = try? decoder.decode(Document.self, from: bytes),
               let rows = document.data.drivers, !rows.isEmpty {
                return rows
            }
        }
        return []
    }

    private static func request(_ base: URL, query: [URLQueryItem]) async throws -> Data? {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)
        parts?.queryItems = query
        guard let url = parts?.url else { throw URLError(.badURL) }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        return data
    }

    private static func match(title: String, folder: String?, folders: [String]) -> String? {
        if let folder, folders.contains(folder) { return folder }
        let key = eventKey(title)
        guard !key.isEmpty else { return nil }
        let exact = folders.filter { eventKey($0) == key }
        if exact.count == 1 { return exact.first }
        let extended = folders.filter { eventKey($0).hasPrefix(key + " in ") }
        return exact.isEmpty && extended.count == 1 ? extended.first : nil
    }

    static func eventKey(_ value: String) -> String {
        words(value)
            .replacingOccurrences(of: #"^\d{4} | \d{4}$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "s o paulo", with: "sao paulo")
            .replacingOccurrences(of: "barcelona catalunya", with: "barcelona")
            .replacingOccurrences(of: "mexico city grand prix", with: "mexican grand prix")
    }

    private static func words(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ")
    }
}

private struct HomeFIADecisionPanel: View {
    typealias API = HomeFIADecisions

    let circuit: FormuliveHomeCircuit
    let season: Int
    let serverURL: URL
    let fadeReach: CGFloat
    let bottomSafeArea: CGFloat
    let detailPage: HomeCircuitDetailPage
    let departingPage: HomeCircuitDetailPage?
    private var showsDecisionsPage: Bool { detailPage == .decisions }
    let onPageSwipe: (DragGesture.Value) -> Void
    let onLapReplay: (HomeLapReplayRequest) -> Void
    @Binding var lapChartEntrance: HomeLapChartEntrance
    @Binding var lapInspector: HomeLapInspectorContent?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var showDocumentNumbers: Bool { false }
    @State private var showsDecisions = true
    @State private var result: API.Result?
    @State private var session: API.Session?
    @State private var lapChartSession: API.Session?
    @State private var tyreChartSession: API.Session?
    @State private var tyreArchive = HomeTyreEvolutionCard.Cache()
    @State private var hasOpenedTyreChart = false
    @State private var positionsZoomed = false
    @State private var positionMode = HomePositionChartMode.position
    @State private var positionTimelineBounds: CGRect?
    @State private var showPositionCatalogLoading = false
    @State private var lapChartZoomed = false
    @State private var swipeWidth: CGFloat = 0
    @State private var lapChartAxisBounds: [HomeLapInspectorContent.Axis: CGRect] = [:]
    private static let swipeSpace = "home-race-control-swipe"
    @State private var archiveSessions: [API.Session: HomeSessionArchive.Session] = [:]
    @State private var sessionCatalogFailed = false
    @State private var sessionCatalogReady = false
    @State private var loadFailed = false
    @State private var retry = 0
    @State private var filterHeight: CGFloat = 32
    @State private var headerHeight: CGFloat = 76
    @State private var titleRowSize: CGSize = .zero
    @State private var titleBubbleWidth: CGFloat = 0
    private var titleRowHeight: CGFloat { max(36, titleRowSize.height) }
    @State private var titleHeight: CGFloat = 20
    private let headerSpacing: CGFloat = 8
    private let blurBelowTitle: CGFloat = 20

    private var chartSessions: [HomeSessionArchive.Session] {
        archiveSessions.values.filter { $0.filter != .preEvent && $0.filter != .unspecified }
            .sorted { $0.dateStart < $1.dateStart }
    }

    private var tyrePracticeSessions: [HomeSessionArchive.Session] {
        chartSessions.filter(\.isPractice)
    }

    private var tyreRaceSessions: [HomeSessionArchive.Session] {
        chartSessions.filter(\.usesFinishOrder)
    }

    private var selectedTyreSessions: [HomeSessionArchive.Session] {
        if let tyreChartSession, let race = tyreRaceSessions.first(where: { $0.filter == tyreChartSession }) {
            return [race]
        }
        if !tyrePracticeSessions.isEmpty { return tyrePracticeSessions }
        return Array(tyreRaceSessions.prefix(1))
    }

    private var positionSessions: [HomeSessionArchive.Session] {
        chartSessions.filter(\.supportsPositionHistory)
    }

    private var positionSession: HomeSessionArchive.Session? {
        if let option = lapChartSession,
           let selected = positionSessions.first(where: { $0.filter == option }) { return selected }
        return positionSessions.first { $0.filter == .race } ?? positionSessions.first
    }

    private var chartSession: HomeSessionArchive.Session? {
        if let option = lapChartSession,
           let archived = chartSessions.first(where: { $0.filter == option }) { return archived }
        return chartSessions.first
    }

    private var blurBand: ClosedRange<CGFloat> {
        let start = max(0, fadeReach + headerHeight - titleRowHeight - headerSpacing)
        let titleBottomInset = max(0, (titleRowHeight - titleHeight) / 2)
        return start...(start + titleRowHeight - titleBottomInset + headerSpacing + blurBelowTitle)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let cases = API.cases(result?.documents ?? [])
            VStack(alignment: .leading, spacing: headerSpacing) {
                HStack(spacing: 8) {
                    sessionFilters(cases.map(\.document))
                    if detailPage == .trackPositions { positionModeButton }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { filterHeight = $0 }
                if showsDecisionsPage {
                    decisionHeader
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            .zIndex(1)
            pageDeck(cases)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .coordinateSpace(name: Self.swipeSpace)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { swipeWidth = $0 }
        .simultaneousGesture(DragGesture(minimumDistance: 26, coordinateSpace: .named(Self.swipeSpace))
            .onEnded(handlePageSwipe))
        .onChange(of: detailPage, initial: true) { _, page in
            if page == .tyreEvolution { hasOpenedTyreChart = true }
            if page != .trackPositions {
                positionsZoomed = false
                positionTimelineBounds = nil
            }
            if page != .lapTimes {
                lapChartZoomed = false
                lapChartAxisBounds.removeAll()
            }
        }
        .task(id: detailPage == .trackPositions && !sessionCatalogReady) {
            showPositionCatalogLoading = false
            guard detailPage == .trackPositions, !sessionCatalogReady else { return }
            do { try await Task.sleep(for: HomeTrackPositionsView.loadingDelay) }
            catch { return }
            if !Task.isCancelled { showPositionCatalogLoading = true }
        }
        .task(id: tyreRequest) {
            guard let tyreRequest else { return }
            await loadTyreChart(tyreRequest)
        }
        .task(id: retry) {
            result = nil
            loadFailed = false
            do {
                let loaded = try await API.load(season: season, serverURL: serverURL,
                                                title: circuit.title, folder: circuit.fiaDocumentFolder)
                try Task.checkCancellation()
                result = loaded
            } catch {
                if !Task.isCancelled { loadFailed = true }
            }
        }
        .task {
            do {
                let loaded = try await HomeSessionArchive.catalogue(
                    season: season, serverURL: serverURL, title: circuit.title, venue: circuit.subtitle
                )
                try Task.checkCancellation()
                archiveSessions = loaded
            } catch {
                guard !Task.isCancelled else { return }
                sessionCatalogFailed = true
            }
            sessionCatalogReady = true
        }
    }

    private var decisionHeader: some View {
        HStack(spacing: 8) {
            Text("Décisions FIA")
                .font(.headline)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { titleHeight = $0 }
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .modifier(HomeGlass(radius: 18))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleBubbleWidth = $0 }
            Spacer(minLength: 0)
            Button {
                HomeHaptics.navigation()
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.32)) {
                    showsDecisions.toggle()
                }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(showsDecisions ? 90 : 0))
                    .frame(width: 36, height: 36)
                    .modifier(HomeGlass(radius: 18))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsDecisions ? "Masquer les décisions FIA" : "Afficher les décisions FIA")
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { titleRowSize = $0 }
        .zIndex(1)
    }

    private var tyreRequest: HomeTyreEvolutionCard.Load? {
        guard hasOpenedTyreChart, sessionCatalogReady, !sessionCatalogFailed else { return nil }
        return HomeTyreEvolutionCard.Load(sessions: selectedTyreSessions.map(\.sessionKey), attempt: tyreArchive.attempt)
    }

    private func loadTyreChart(_ request: HomeTyreEvolutionCard.Load) async {
        guard tyreArchive.completed != request else { return }
        let sessions = selectedTyreSessions
        let loaded = await HomeTyreEvolutionCard.load(sessions, serverURL: serverURL)
        guard !Task.isCancelled, tyreRequest == request else { return }
        tyreArchive.datasets = loaded
        if let selected = tyreArchive.selectedDriver,
           !loaded.contains(where: { dataset in
               dataset.data.series.contains { $0.id == selected && !$0.points.isEmpty }
           }) {
            tyreArchive.selectedDriver = nil
        }
        let available = Set(loaded.map { $0.session.sessionKey })
        tyreArchive.missing = sessions.filter { !available.contains($0.sessionKey) }.map { $0.filter.rawValue }
        tyreArchive.completed = request
    }

    private func pageDeck(_ cases: [API.CaseGroup]) -> some View {
        let pages = HomeCircuitDetailPage.allCases.filter { $0 == detailPage || $0 == departingPage }
        let travel = max(1, swipeWidth + 16)
        let fromRight = departingPage.map { $0.rawValue < detailPage.rawValue } ?? true
        return ZStack(alignment: .topLeading) {
            ForEach(pages, id: \.self) { page in
                let active = page == detailPage
                pageContent(page, cases: cases)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .offset(x: active ? 0 : (fromRight ? -travel : travel))
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .offset(x: fromRight ? travel : -travel),
                        removal: .identity
                    ))
                    .allowsHitTesting(active)
                    .accessibilityHidden(!active)
            }
        }
    }

    @ViewBuilder
    private func pageContent(_ page: HomeCircuitDetailPage, cases: [API.CaseGroup]) -> some View {
        if page == .results {
            resultsPanel
        } else if page != .decisions {
            lapTimesPanel(page)
        } else if showsDecisions {
            VStack(alignment: .leading, spacing: 0) {
                if !(result?.documents.isEmpty ?? true) {
                    let documents = result?.documents ?? []
                    let participants = API.Participants(documents: documents)
                    let overlap = fadeReach + headerHeight
                    let blackHeight = blurBand.lowerBound
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            if loadFailed || (result?.failures ?? 0) > 0 {
                                retryMessage("Certains documents FIA sont indisponibles.")
                            } else if session == .preEvent, result != nil,
                                      !cases.contains(where: { $0.document.session == .preEvent }) {
                                Text("Aucun document d’avant GP disponible.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            } else if let session, !cases.contains(where: { $0.document.session == session }) {
                                Text("Aucune décision FIA pour cette session.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            ForEach(API.Category.allCases, id: \.self) { category in
                                let groups = cases.filter { group in
                                    group.category == category && (session == nil
                                        || group.document.session == session)
                                }
                                if !groups.isEmpty {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text(category.rawValue).font(.subheadline.bold())
                                            .accessibilityAddTraits(.isHeader)
                                            .modifier(HomeFIAScrollBlur(band: blurBand))
                                        ForEach(groups) { group in
                                            let document = group.document
                                            let lines = participants.lines(for: document)
                                            decisionRow(document, participants: lines) {
                                                decisionDetails(document, participants: lines)
                                                if !group.summons.isEmpty {
                                                    Text("Convocations liées")
                                                        .font(.subheadline.bold())
                                                        .accessibilityAddTraits(.isHeader)
                                                        .modifier(HomeFIAScrollBlur(band: blurBand))
                                                    ForEach(group.summons) { summons in
                                                        let lines = participants.lines(for: summons)
                                                        decisionRow(summons, participants: lines) {
                                                            decisionDetails(summons, participants: lines)
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(12)
                                    .background {
                                        Color.clear
                                            .modifier(HomeGlass(radius: 18))
                                            .modifier(HomeFIAScrollSurfaceFade(band: blurBand))
                                            .allowsHitTesting(false)
                                    }
                                }
                            }
                        }
                        .padding(.top, overlap + headerSpacing + 14)
                        .padding(.bottom, bottomSafeArea + 16)
                    }
                    .coordinateSpace(name: HomeFIAScrollBlur.space)
                    .mask(alignment: .top) {
                        VStack(spacing: 0) {
                            // The list fades into the black page behind the header.
                            LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                                .frame(height: blackHeight)
                            Color.white
                        }
                    }
                    .padding(.top, -overlap)
                    .id(session)
                } else if let result {
                    if result.failures > 0 {
                        retryMessage("Les décisions FIA sont indisponibles.")
                    } else {
                        Text("Aucune décision FIA disponible pour ce Grand Prix.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else if loadFailed {
                    retryMessage("Impossible de charger les décisions FIA.")
                } else {
                    ProgressView("Chargement…").font(.footnote)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(foldTransition(offset: -titleRowHeight / 2))
        }
    }

    private func handlePageSwipe(_ value: DragGesture.Value) {
        guard value.startLocation.y > filterHeight else { return }
        if detailPage == .trackPositions {
            if positionTimelineBounds?.contains(value.startLocation) == true { return }
            if positionsZoomed { return }
        }
        if detailPage == .lapTimes {
            if lapChartZoomed || lapChartAxisBounds.values.contains(where: { $0.contains(value.startLocation) }) {
                return
            }
        }
        onPageSwipe(value)
    }

    @ViewBuilder
    private var resultsPanel: some View {
        if !sessionCatalogReady {
            ProgressView("Recherche des sessions…").font(.footnote)
        } else if sessionCatalogFailed {
            Text("Archives de session indisponibles.").font(.footnote).foregroundStyle(.secondary)
        } else if let archived = chartSession {
            ScrollView {
                HomeSessionResultsCard(session: archived, serverURL: serverURL, eventTitle: circuit.title,
                                       documents: result?.documents ?? [], onLapReplay: onLapReplay)
                    .id(archived.sessionKey)
                    .modifier(HomeCircuitFooterClearance())
            }
        } else {
            Text("Aucune session chronométrée disponible.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func lapTimesPanel(_ page: HomeCircuitDetailPage) -> some View {
        if page == .tyreEvolution && !sessionCatalogFailed {
            HomeTyreEvolutionCard(loading: !sessionCatalogReady || tyreArchive.completed != tyreRequest,
                                  cache: $tyreArchive, entrance: $lapChartEntrance)
        } else if !sessionCatalogReady {
            if page != .trackPositions || showPositionCatalogLoading {
                ProgressView("Recherche des sessions…")
                    .font(.footnote)
            }
        } else if sessionCatalogFailed {
            Text("Archives de session indisponibles.")
                .font(.footnote).foregroundStyle(.secondary)
        } else if page == .trackPositions {
            if let archived = positionSession {
                HomeTrackPositionsView(session: archived, serverURL: serverURL,
                                       documents: result?.documents ?? [], standings: result?.championship ?? [],
                                       mode: positionMode, axisSpace: Self.swipeSpace, zoomed: $positionsZoomed,
                                       timelineBounds: $positionTimelineBounds)
                    .id(archived.sessionKey)
            } else {
                Text("Aucune qualification, aucun sprint ou aucune course disponible.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } else if let archived = chartSession {
            HomeLapTimesCard(session: archived, serverURL: serverURL, standings: result?.championship ?? [],
                             page: page, axisSpace: Self.swipeSpace, zoomed: $lapChartZoomed,
                             axisBounds: $lapChartAxisBounds, entrance: $lapChartEntrance, inspector: $lapInspector)
        } else {
            Text("Aucune session chronométrée disponible.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func foldTransition(offset: CGFloat) -> AnyTransition {
        let titleCenter = min(1, titleBubbleWidth / (2 * max(1, titleRowSize.width)))
        return .scale(scale: 0.02, anchor: UnitPoint(x: titleCenter, y: 0))
            .combined(with: .offset(x: 0, y: offset))
            .combined(with: .opacity)
    }

    private var positionModeButton: some View {
        Button {
            HomeHaptics.selection()
            positionMode = positionMode == .position ? .time : .position
        } label: {
            Text(positionMode.rawValue)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .frame(height: 27)
                .modifier(HomeGlass(radius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Mode du graphique")
        .accessibilityValue(positionMode.rawValue)
        .accessibilityHint(positionMode == .position ? "Afficher les écarts en secondes" : "Afficher les positions")
        .fixedSize()
    }

    private func sessionFilters(_ documents: [API.Document]) -> some View {
        let available = Set(documents.map(\.session)).union(archiveSessions.keys).union([.preEvent])
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if detailPage == .tyreEvolution {
                    if !tyrePracticeSessions.isEmpty {
                        tyreFilterButton("Essais libres", session: nil)
                    }
                    ForEach(tyreRaceSessions, id: \.sessionKey) { archived in
                        tyreFilterButton(archived.filter.rawValue, session: archived.filter)
                    }
                } else if !showsDecisionsPage {
                    let options = detailPage == .trackPositions ? positionSessions : chartSessions
                    ForEach(options, id: \.sessionKey) { archived in
                        filterButton(archived.filter.rawValue, session: archived.filter)
                    }
                } else {
                    filterButton("Toutes", session: nil)
                    ForEach(API.Session.allCases.filter { available.contains($0) }, id: \.self) { option in
                        filterButton(option.rawValue, session: option)
                    }
                }
            }
        }
    }

    private func tyreFilterButton(_ title: String, session option: API.Session?) -> some View {
        let selected = option == nil ? selectedTyreSessions.first?.isPractice == true
            : selectedTyreSessions.first?.filter == option
        return Button {
            if !selected { HomeHaptics.selection() }
            tyreChartSession = option
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(.white.opacity(selected ? 0.22 : 0.07), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func filterButton(_ title: String, session option: API.Session?) -> some View {
        let selectedArchive = detailPage == .trackPositions ? positionSession : chartSession
        let selected = showsDecisionsPage ? session == option : selectedArchive?.filter == option
        return Button {
            if !selected { HomeHaptics.selection() }
            if showsDecisionsPage { session = option }
            else { lapChartSession = option }
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(.white.opacity(selected ? 0.22 : 0.07), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func decisionDetails(_ document: API.Document, participants: [API.Participants.Line]) -> some View {
        ForEach(participants.indices.dropFirst(2), id: \.self) { index in
            participantLine(participants[index], outcome: document.outcome)
                .modifier(HomeFIAScrollBlur(band: blurBand))
        }
        field("Heure de l’incident", document.data.incidentTime)
        field("Heure de convocation", document.data.hearingTime)
        field("Faits", document.data.fact)
        field("Infraction", document.data.infringement)
        field("Décision", document.data.decision)
        field("Motifs", document.data.reason)
        field("Rapport FIA", document.data.report ?? document.data.text)
        field("Notes", document.data.notes?.joined(separator: "\n\n"))
        if let threshold = document.data.thresholdHeatIndexC {
            field("Seuil d’indice de chaleur", "\(threshold.formatted()) °C")
        }
        if let length = document.data.centrelineKm {
            field("Longueur du circuit", "\(length.formatted()) km")
        }
        if let entries = document.data.entries {
            ForEach(entries.indices, id: \.self) { index in
                Text(entries[index].summary).font(.footnote)
                    .modifier(HomeFIAScrollBlur(band: blurBand))
            }
        }
    }

    private func decisionRow<Details: View>(
        _ document: API.Document, participants: [API.Participants.Line], @ViewBuilder details: @escaping () -> Details
    ) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                details()
            }
            .padding(.top, 6)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(" ").font(.subheadline.weight(.medium))
                    .hidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .leading) {
                        HStack(spacing: 5) {
                            Text(document.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                                .accessibilityLabel(Text("\(document.title), \(document.outcome.rawValue)"))
                            if showDocumentNumbers, let number = document.number {
                                Text("Doc. \(number)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(Color.gray)
                                    .fixedSize()
                            }
                        }
                        .modifier(HomeFIAScrollBlur(band: blurBand))
                    }
                ForEach(0..<2, id: \.self) { index in
                    Text(" ").font(.caption)
                        .hidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .leading) {
                            if participants.indices.contains(index) {
                                participantLine(participants[index], outcome: document.outcome)
                                    .modifier(HomeFIAScrollBlur(band: blurBand))
                            }
                        }
                }
            }
        }
        .disclosureGroupStyle(HomeFIADecisionDisclosureStyle(blurBand: blurBand))
        .padding(8)
        .background {
            RoundedRectangle(cornerRadius: 10)
                .fill(.white.opacity(0.05))
                .modifier(HomeFIAScrollSurfaceFade(band: blurBand))
                .allowsHitTesting(false)
        }
    }

    private func participantLine(_ line: API.Participants.Line, outcome: API.Outcome) -> some View {
        let highlight = line.targeted && outcome != .information
        let teamTarget = outcome == .teamPenalty || line.driver.isEmpty
        let driver = Text(line.driver)
            .foregroundColor(highlight && !teamTarget ? outcome.color : .gray)
        let team = Text(line.team)
            .foregroundColor(highlight && teamTarget ? outcome.color : .gray)
        let separator = line.driver.isEmpty || line.team.isEmpty ? "" : " — "
        return Text("\(driver)\(Text(separator).foregroundColor(.gray))\(team)")
            .font(.caption)
            .lineLimit(1)
            .minimumScaleFactor(0.45)
    }

    @ViewBuilder
    private func field(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption2).foregroundStyle(.secondary)
                Text(value).font(.footnote)
            }
            .modifier(HomeFIAScrollBlur(band: blurBand))
        }
    }

    private func retryMessage(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(message).font(.footnote).foregroundStyle(.secondary)
            Button("Réessayer") {
                HomeHaptics.selection()
                retry += 1
            }.font(.footnote)
        }
    }
}

private struct HomeFIAScrollBlur: ViewModifier {
    static let space = "home-fia-decisions-scroll"
    let band: ClosedRange<CGFloat>
    func body(content: Content) -> some View {
        let space = Self.space
        let band = self.band
        return content.visualEffect { content, geometry in
            let y = geometry.frame(in: .named(space)).midY
            let progress = min(1, max(0, (band.upperBound - y) / max(1, band.upperBound - band.lowerBound)))
            let eased = progress * progress * (3 - 2 * progress)
            return content.blur(radius: 18 * eased)
        }
    }
}

private struct HomeFIAScrollSurfaceFade: ViewModifier {
    let band: ClosedRange<CGFloat>

    func body(content: Content) -> some View {
        content.mask {
            GeometryReader { geometry in
                let frame = geometry.frame(in: .named(HomeFIAScrollBlur.space))
                let height = max(1, frame.height)
                LinearGradient(
                    colors: [.white.opacity(0.25), .white],
                    startPoint: UnitPoint(x: 0.5, y: (band.lowerBound - frame.minY) / height),
                    endPoint: UnitPoint(x: 0.5, y: (band.upperBound - frame.minY) / height)
                )
            }
        }
    }
}

private struct HomeFIADecisionDisclosureStyle: DisclosureGroupStyle {
    let blurBand: ClosedRange<CGFloat>

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                HomeHaptics.navigation()
                configuration.isExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    configuration.label
                    Spacer(minLength: 8)
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.gray)
                        .frame(width: 12)
                        .accessibilityHidden(true)
                        .modifier(HomeFIAScrollBlur(band: blurBand))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "Déplié" : "Replié")

            if configuration.isExpanded { configuration.content }
        }
    }
}

nonisolated private enum HomeSessionArchive {
    struct Meeting: Decodable, Sendable {
        let meetingKey: Int
        let meetingName: String
        let circuitShortName: String?
        let location: String?
    }

    struct Session: Decodable, Sendable {
        let meetingKey: Int
        let sessionKey: Int
        let sessionName: String
        let dateStart: String
        let dateEnd: String?
        let circuitKey: Int?
        let circuitShortName: String?
        let location: String?
        let countryName: String?
        let year: Int?

        var filter: HomeFIADecisions.Session {
            HomeFIADecisions.Session.resolve(sessionName, filename: "")
        }

        var usesFinishOrder: Bool { filter == .race || filter == .sprint }
        var supportsPositionHistory: Bool { usesFinishOrder || filter == .qualifying || filter == .sprintQualifying }

        var isPractice: Bool {
            filter == .practice1 || filter == .practice2 || filter == .practice3
        }
    }

    struct Driver: Decodable, Sendable {
        let driverNumber: Int
        let fullName: String?
        let nameAcronym: String?
        let teamColour: String?
        let teamName: String?
    }

    struct Lap: Decodable, Sendable {
        let driverNumber: Int
        let lapNumber: Int
        let dateStart: String?
        let lapDuration: Double?
        let durationSector1: Double?
        let durationSector2: Double?
        let durationSector3: Double?
        let isPitOutLap: Bool?
        let isPitInLap: Bool?
        let isDeleted: Bool?
    }

    private struct Position: Decodable, Sendable {
        let driverNumber: Int
        let position: Int
        let date: String
    }

    private struct Control: Decodable, Sendable {
        let driverNumber: Int?
        let message: String
        let category: String?
        let status: String?
        let date: String?
        let flag: String?
        let scope: String?
        let sector: Int?
    }

    struct Row: Identifiable, Sendable {
        let id: Int
        let name: String
        let code: String
        let teamColour: String?
        let position: Int?
        let best: Lap?
        let completedLaps: Int
        let timedLaps: Int
        let medianLap: Double?
        let teamName: String?
    }

    static func recentDriverSessions(year: Int, serverURL: URL) async throws -> [Session] {
        let query = [URLQueryItem(name: "year", value: String(year))]
        let sessions = try await fetch([Session].self, "sessions", serverURL, query)
        return Array(sessions.filter { session in
            session.filter != .unspecified && (date(session.dateStart).map { $0 <= .now } ?? false)
        }.sorted { $0.dateStart > $1.dateStart }.prefix(5))
    }

    struct ProfileTelemetry: Sendable {
        let sessionKey: Int
        let date: String
        let label: String
        let stop: Double?
        let stops: [Double]
        let best: Double?
        let median: Double?
    }

    private struct ProfilePitReport: Decodable, Sendable {
        let driverNumber: Int
        let lapNumber: Int?
        let stopDuration: Double?
    }

    @concurrent static func profileTelemetry(year: Int, driver: HomeDriverArchive.Driver,
                                             events: [HomeDriverArchive.GrandPrix], serverURL: URL) async -> [ProfileTelemetry] {
        let query = [URLQueryItem(name: "year", value: String(year))]
        guard let calendar = try? await fetch([Session].self, "sessions", serverURL, query) else { return [] }
        let races = calendar.filter { session in
            session.filter == .race && session.dateEnd.flatMap(date).map { $0 <= .now } == true
        }.sorted { $0.dateStart < $1.dateStart }
        var samples: [ProfileTelemetry] = []
        let names = Set([driver.name, driver.fullName].map(HomeDriverArchive.nameKey))
        let calendarEvents = events.filter { $0.year == year }
        for session in races {
            if Task.isCancelled { return [] }
            let date = String(session.dateStart.prefix(10))
            let flag = calendarEvents.first { $0.date == date }?.flag ?? session.countryName.flatMap { country in
                Locale.Region.isoRegions.first(where: {
                    Locale(identifier: "en_US").localizedString(forRegionCode: $0.identifier)?
                        .caseInsensitiveCompare(country) == .orderedSame
                }).map {
                    $0.identifier.unicodeScalars.compactMap { UnicodeScalar($0.value + 127397) }.map { String($0) }.joined()
                }
            }
            guard let roster = try? await driverRoster(for: session, serverURL: serverURL),
                  let car = roster.first(where: {
                      $0.fullName.map { names.contains(HomeDriverArchive.nameKey($0)) } == true
                          || (driver.abbreviation != nil && $0.nameAcronym == driver.abbreviation)
                  }) else { continue }
            let query = sessionQuery(session) + [URLQueryItem(name: "driver_number", value: String(car.driverNumber))]
            async let lapRows = optional([Lap].self, "laps", serverURL, query)
            async let reports = optional([ProfilePitReport].self, "pit_detail", serverURL,
                                         query + [URLQueryItem(name: "kind", value: "report")])
            let (laps, pitReports) = await (lapRows, reports)
            let times = (laps ?? []).compactMap { lap -> Double? in
                guard lap.driverNumber == car.driverNumber, lap.isPitOutLap != true, lap.isPitInLap != true,
                      lap.isDeleted != true, let time = lap.lapDuration, time.isFinite, time > 0 else { return nil }
                return time
            }.sorted()
            let median: Double? = times.isEmpty ? nil : (times[times.count / 2] + times[(times.count - 1) / 2]) / 2
            let stops = (pitReports ?? []).filter { $0.driverNumber == car.driverNumber }
            let byLap = Dictionary(grouping: stops, by: \.lapNumber)
            let durations = byLap.values.compactMap { rows in
                rows.compactMap(\.stopDuration).last { $0.isFinite && $0 > 0 }
            }.sorted()
            samples.append(ProfileTelemetry(sessionKey: session.sessionKey, date: session.dateStart, label: flag ?? "🏁",
                                            stop: durations.first, stops: durations,
                                            best: times.first, median: median))
        }
        return samples
    }

    static func latestDriverRace(year: Int, serverURL: URL) async throws -> (session: Session, meeting: Meeting)? {
        let query = [URLQueryItem(name: "year", value: String(year))]
        async let sessionRows = fetch([Session].self, "sessions", serverURL, query)
        async let meetingRows = fetch([Meeting].self, "meetings", serverURL, query)
        let (sessions, meetings) = try await (sessionRows, meetingRows)
        guard let session = sessions.filter({ row in
            row.filter == .race && (row.dateEnd.flatMap(date).map { $0 <= .now } ?? false)
        }).max(by: { $0.dateStart < $1.dateStart }),
              let meeting = meetings.first(where: { $0.meetingKey == session.meetingKey }) else { return nil }
        return (session, meeting)
    }

    static func driverRoster(for session: Session, serverURL: URL) async throws -> [Driver] {
        try await fetch([Driver].self, "drivers", serverURL, sessionQuery(session))
    }

    struct Results: Sendable {
        let rows: [Row]
        let validityChecked: Bool

        var replayRows: [Row] {
            rows.filter { $0.best?.dateStart != nil }
        }
    }

    struct Location: Decodable, Sendable {
        let date: String
        let x: Double
        let y: Double
    }

    struct Telemetry: Decodable, Sendable {
        let date: String
        let speed: Double?
        let throttle: Double?
        let brake: Double?
        let nGear: Int?
    }

    struct Segment: Decodable, Sendable {
        let driverNumber: Int
        let lapNumber: Int
        let date: String
        let kind: String
        let sectorNumber: Int?
        let segmentIndex: Int?
        let status: Int?
        let sectorDuration: Double?
        let colour: String?
    }

    struct Sample<Value: Sendable>: Sendable {
        let time: Double
        let value: Value
    }

    struct Trace: Identifiable, Sendable {
        let driver: Row
        let duration: Double
        let positions: [Sample<CGPoint>]
        let telemetry: [Sample<Telemetry>]

        var id: Int { driver.id }

        func telemetry(at time: Double) -> Telemetry? {
            guard !telemetry.isEmpty, time >= telemetry[0].time, time <= telemetry[telemetry.count - 1].time else { return nil }
            let sample = telemetry[HomeSessionArchive.sampleIndex(telemetry, at: time)]
            return time - sample.time <= 0.8 ? sample.value : nil
        }
    }

    static func catalogue(season: Int, serverURL: URL, title: String, venue: String) async throws
        -> [HomeFIADecisions.Session: Session] {
        let query = [URLQueryItem(name: "year", value: String(season))]
        async let meetings = fetch([Meeting].self, "meetings", serverURL, query)
        async let sessions = fetch([Session].self, "sessions", serverURL, query)
        let (events, archive) = try await (meetings, sessions)
        let name = HomeFIADecisions.eventKey(title)
        let exact = events.filter { HomeFIADecisions.eventKey($0.meetingName) == name }
        let place = HomeFIADecisions.eventKey(venue)
        let byVenue = events.filter { meeting in
            !place.isEmpty && [meeting.circuitShortName, meeting.location].compactMap { $0 }
                .contains { HomeFIADecisions.eventKey($0) == place }
        }
        let matches = exact.isEmpty ? byVenue : exact
        guard matches.count == 1, let event = matches.first else { return [:] }
        var result: [HomeFIADecisions.Session: Session] = [:]
        for session in archive.filter({ $0.meetingKey == event.meetingKey }).sorted(by: { $0.dateStart < $1.dateStart }) {
            if session.filter != .unspecified { result[session.filter] = session }
        }
        return result
    }

    @concurrent static func results(for session: Session, serverURL: URL,
                                    documents: [HomeFIADecisions.Document]) async throws -> Results {
        let query = sessionQuery(session)
        async let lapRows = fetch([Lap].self, "laps", serverURL, query)
        async let driverRows = optional([Driver].self, "drivers", serverURL, query)
        async let positionRows = optional([Position].self, "position", serverURL, query)
        async let controlRows = optional([Control].self, "race_control", serverURL, query)
        let (laps, drivers, positions, controls) = try await (lapRows, driverRows, positionRows, controlRows)
        try Task.checkCancellation()

        let deletionNotices = (controls ?? []).filter {
            $0.message.localizedCaseInsensitiveContains("deleted") &&
                $0.message.localizedCaseInsensitiveContains("lap")
        }
        let controlDeletions = deletionNotices.compactMap { notice -> (Int, Double)? in
            let car = notice.driverNumber ?? Int(capture(#"(?i)\bcar\s+(\d+)\b"#, notice.message) ?? "")
            guard let car, let time = capture(#"\b(\d{1,2}:\d{2}\.\d{3})\b"#, notice.message),
                  let seconds = lapSeconds(time) else { return nil }
            return (car, seconds)
        }
        let fiaDeletions = documents.filter { $0.kind == "deleted_lap_times" && $0.session == session.filter }
            .flatMap { $0.data.entries ?? [] }

        let byDriver = Dictionary(grouping: laps, by: \.driverNumber)
        var latestPositions: [Int: Position] = [:]
        for position in positions ?? [] {
            if let previous = latestPositions[position.driverNumber], previous.date > position.date { continue }
            latestPositions[position.driverNumber] = position
        }
        let roster = Dictionary(grouping: drivers ?? [], by: \.driverNumber)
        let numbers = Set(byDriver.keys).union(roster.keys).union(latestPositions.keys)
        var rows: [Row] = []
        for number in numbers {
            let driverLaps = byDriver[number] ?? []
            let timed = driverLaps.filter { lap in
                guard let duration = lap.lapDuration, duration.isFinite, duration > 0,
                      lap.isPitOutLap != true, lap.isDeleted != true else { return false }
                if controlDeletions.contains(where: { $0.0 == number && abs($0.1 - duration) < 0.001 }) {
                    return false
                }
                return !fiaDeletions.contains { entry in
                    guard entry.carNumber == number else { return false }
                    return entry.lapNumber == lap.lapNumber
                        || (entry.lapTime.flatMap(lapSeconds).map { abs($0 - duration) < 0.001 } ?? false)
                }
            }.sorted { ($0.lapDuration ?? .infinity, $0.lapNumber) < ($1.lapDuration ?? .infinity, $1.lapNumber) }
            let middle = timed.count / 2
            let medianLap: Double?
            if timed.isEmpty {
                medianLap = nil
            } else if timed.count.isMultiple(of: 2) {
                medianLap = ((timed[middle - 1].lapDuration ?? 0) + (timed[middle].lapDuration ?? 0)) / 2
            } else {
                medianLap = timed[middle].lapDuration
            }
            let driver = roster[number]?.first
            rows.append(Row(id: number, name: driver?.fullName ?? "Pilote #\(number)",
                            code: driver?.nameAcronym ?? "#\(number)", teamColour: driver?.teamColour,
                            position: latestPositions[number]?.position, best: timed.first,
                            completedLaps: driverLaps.map(\.lapNumber).max() ?? 0,
                            timedLaps: timed.count, medianLap: medianLap, teamName: driver?.teamName))
        }
        let hasPositions = !latestPositions.isEmpty
        rows.sort { lhs, rhs in
            if hasPositions {
                let left = lhs.position ?? Int.max
                let right = rhs.position ?? Int.max
                if left != right { return left < right }
            }
            let left = lhs.best?.lapDuration ?? .infinity
            let right = rhs.best?.lapDuration ?? .infinity
            return left == right ? lhs.id < rhs.id : left < right
        }
        return Results(rows: rows, validityChecked: controls != nil && controlDeletions.count == deletionNotices.count)
    }

    private struct TyreChange: Decodable, Sendable {
        let driverNumber: Int
        let date: String
        let compound: String
        let stintNumber: Int?
        let tyreAgeAtStart: Int?
        let isNew: Bool?
    }

    private struct TyreStint: Decodable, Sendable {
        let driverNumber: Int
        let stintNumber: Int
        let lapStart: Int?
        let lapEnd: Int?
        let compound: String
        let tyreAgeAtStart: Int?
    }

    private struct PitEntry: Decodable, Sendable {
        let driverNumber: Int
        let date: String
        let lapNumber: Int?
    }

    struct LapTimeSeries: Identifiable, Sendable {
        struct Point: Sendable {
            let minute: Double
            let duration: TimeInterval
            let stint: Int
            let compound: String?
            let lapNumber: Int
            let freshTyres: Bool?
        }

        let id: Int
        let driver: Driver?
        var points: [Point]

        var code: String { driver?.nameAcronym ?? "#\(id)" }
        var teamKey: String {
            let name = driver?.teamName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !name.isEmpty { return name.lowercased() }
            return driver?.teamColour?.uppercased() ?? "#\(id)"
        }
    }

    private struct WeatherObservation: Decodable, Sendable {
        let date: String
        let kind: String
        let airTemperature: Double?
        let trackTemperature: Double?
        let rainfall: Double?
        let windSpeed: Double?
    }

    private struct TrackPresenceWire: Decodable, Sendable {
        let driverNumber: Int
        let date: String
        let inPit: Bool?
        let retired: Bool?
    }

    struct TrackPresenceSample: Sendable {
        let minute: Double
        let count: Int
    }

    @concurrent static func trackPresence(for session: Session, serverURL: URL,
                                          start: Date) async throws -> [TrackPresenceSample] {
        let query = sessionQuery(session) + [URLQueryItem(name: "kind", value: "status")]
        let rows = try await fetch([TrackPresenceWire].self, "pit_detail", serverURL, query)
        let events = rows.compactMap { row -> (Date, TrackPresenceWire)? in
            date(row.date).map { ($0, row) }
        }.sorted { $0.0 < $1.0 }
        var inPit: [Int: Bool] = [:]
        var retired: Set<Int> = []
        var onTrack: Set<Int> = []
        var samples: [TrackPresenceSample] = []
        for (date, row) in events {
            if let value = row.inPit { inPit[row.driverNumber] = value }
            if let value = row.retired {
                if value { retired.insert(row.driverNumber) }
                else { retired.remove(row.driverNumber) }
            }
            if inPit[row.driverNumber] == false && !retired.contains(row.driverNumber) {
                onTrack.insert(row.driverNumber)
            } else {
                onTrack.remove(row.driverNumber)
            }
            guard !inPit.isEmpty else { continue }
            let minute = date.timeIntervalSince(start) / 60
            let sample = TrackPresenceSample(minute: minute, count: onTrack.count)
            if samples.last?.minute == minute {
                samples[samples.count - 1] = sample
            } else if samples.last?.count != sample.count {
                samples.append(sample)
            }
        }
        return samples
    }

    struct TrackFlagSample: Sendable {
        let minute: Double
        let flag: CircuitRaceFlag?
    }

    struct LapTimeChartData: Sendable {
        let series: [LapTimeSeries]
        let sessionStart: Date
        let endMinute: Double
        let pitWindowBoundaries: [Double]
        let raceControlAvailable: Bool
        let trackFlags: [TrackFlagSample]
    }

    private struct PaceExclusions {
        struct Period {
            let start: TimeInterval
            let end: TimeInterval
        }

        let neutralisations: [Period]
        let blueFlags: [Int: [TimeInterval]]
        let trackFlags: [TrackFlagSample]

        init(_ messages: [Control], sessionStart: Date) {
            let events = messages.compactMap { row -> CircuitRaceControlEvent? in
                guard let stamp = row.date, let timestamp = HomeSessionArchive.date(stamp) else { return nil }
                let scope = row.scope?.uppercased() == "TIMINGSECTOR" ? "SECTOR" : row.scope
                let wire = CircuitRaceControlWire(date: stamp, message: row.message,
                    category: row.category, flag: row.flag, scope: scope, sector: row.sector,
                    driver_number: row.driverNumber, status: row.status)
                return CircuitRaceControlEvent(time: timestamp.timeIntervalSince1970, wire: wire)
            }
            let frames = CircuitRaceControlHistory(events: events, countsTrackLimits: false).frames
            var periods: [Period] = []
            var flags: [TrackFlagSample] = []
            var opened: TimeInterval?
            for (index, frame) in frames.enumerated() {
                // A synthetic TrackStatus clear and its replacement flag can share an instant.
                if index + 1 < frames.count, frames[index + 1].time == frame.time { continue }
                if flags.isEmpty || flags.last?.flag != frame.state.flag {
                    let minute = (frame.time - sessionStart.timeIntervalSince1970) / 60
                    flags.append(TrackFlagSample(minute: minute, flag: frame.state.flag))
                }
                switch frame.state.flag {
                case .some(.yellow), .some(.doubleYellow), .some(.red), .some(.safetyCar), .some(.virtualSafetyCar):
                    if opened == nil { opened = frame.time }
                default:
                    if let start = opened {
                        periods.append(Period(start: start, end: frame.time))
                        opened = nil
                    }
                }
            }
            if let start = opened { periods.append(Period(start: start, end: .infinity)) }
            neutralisations = periods
            trackFlags = flags

            var byDriver: [Int: [TimeInterval]] = [:]
            for event in events where event.wire.flag?.uppercased() == "BLUE"
                && event.wire.scope?.uppercased() == "DRIVER" {
                for driver in CircuitDecisionParser.drivers(event.wire) {
                    byDriver[driver, default: []].append(event.time)
                }
            }
            blueFlags = byDriver
        }

        func affects(driver: Int, from start: Date, to end: Date) -> Bool {
            let start = start.timeIntervalSince1970
            let end = end.timeIntervalSince1970
            return neutralisations.contains { $0.start < end && $0.end > start }
                || (blueFlags[driver]?.contains { start <= $0 && $0 < end } ?? false)
        }
    }

    struct PositionHistory: Sendable {
        struct Point: Sendable {
            let x: Double
            let rank: Int
            var tyre: String? = nil
            var fastest = false
            var penalised = false
            var gap: Double? = nil
            var lap: Int? = nil
        }

        struct Trace: Sendable {
            let id: Int
            let code: String
            let driver: Driver?
            let points: [Point]
            let timePoints: [Point]
            let racePlayback: [PlaybackSample]
            let positionUpdates: [Point]
        }

        struct PlaybackSample: Sendable {
            let time: Double
            let x: Double
            let speed: Double

            func position(toward next: Self, at time: Double) -> Double {
                let duration = next.time - self.time
                let progress = min(1, max(0, (time - self.time) / duration))
                let remaining = 1 - progress
                let blend = progress * progress * (3 - 2 * progress)
                let startTangent = progress * remaining * remaining * speed
                let endTangent = progress * progress * remaining * next.speed
                let position = x + (next.x - x) * blend + duration * (startTangent - endTangent)
                return min(next.x, max(x, position))
            }

            func playbackTime(toward next: Self, at position: Double) -> Double {
                var low = time
                var high = next.time
                for _ in 0..<20 {
                    let midpoint = (low + high) / 2
                    if self.position(toward: next, at: midpoint) < position { low = midpoint }
                    else { high = midpoint }
                }
                return (low + high) / 2
            }
        }

        struct LappingGuide: Sendable {
            struct Crossing: Sendable {
                let time: Double
                let x: Double
                let driver: Int
                let approachTime: Double
                let approachX: Double
            }

            struct Boundary: Sendable {
                let x: Double
                let rank: Double
                let gap: Double
            }

            let laps: Int
            let crossings: [Crossing]
            let boundary: [Boundary]
        }

        struct LappedFinish: Sendable {
            let rank: Int
            let laps: Int
        }

        struct Flag: Sendable {
            let start: Double
            let end: Double
            let state: CircuitRaceFlag
            let zones: [FlagZone]
        }

        struct FlagZone: Hashable, Sendable {
            let number: Int
            let timed: Bool

            var title: String { timed ? "S\(number)" : "Z\(number)" }
        }

        struct Phase: Sendable {
            let start: Double
            let end: Double
            let title: String
        }

        let traces: [Trace]
        let flags: [Flag]
        let phases: [Phase]
        let end: Double
        let nominalEnd: Double
        let playbackEnd: Double
        let lappingGuides: [LappingGuide]
        let lappedFinish: [LappedFinish]
        let lastRank: Int
        let overviewRanks: [Int: PositionDetails.RankPath]
        let isQualifying: Bool
        let start: Date
        let lapClock: PositionLapClock
        let laps: [Lap]

        static func loading(for session: Session) -> Self {
            let qualifying = !session.usesFinishOrder
            let length = qualifying ? 10.0 : 7.0
            let start = Date.distantPast
            return .init(traces: [], flags: [], phases: [], end: length, nominalEnd: length,
                         playbackEnd: length, lappingGuides: [], lappedFinish: [],
                         lastRank: (session.year ?? 0) >= 2026 ? 22 : 20,
                         overviewRanks: [:], isQualifying: qualifying, start: start,
                         lapClock: PositionLapClock(leaders: [:], start: start), laps: [])
        }

        func coordinate(at stamp: Date) -> Double? {
            let minute = stamp.timeIntervalSince(start) / 60
            guard minute >= 0 else { return nil }
            return isQualifying ? minute : lapClock.coordinate(minute)
        }
    }

    struct PositionDetails: Sendable {
        struct Split: Sendable {
            let x: Double
            let lap: Int
            let sector: Int
            let segment: Int?
            let fastest: Bool
        }

        struct RankChange: Sendable {
            let event: Double
            let start: Double
            let end: Double
            let delta: Double
            let measured: Double
        }

        struct RankVertex: Sendable {
            let x: Double
            let rank: Double
        }

        struct RankPath: Sendable {
            let initial: Double
            let start: Double
            let end: Double
            let changes: [RankChange]
            let anchors: [RankVertex]
            let vertices: [RankVertex]
        }

        enum Resolution: Hashable, Sendable {
            case lap, sector, miniSector

            var minimumWidthPerRank: Double {
                switch self {
                case .lap: 0.28
                case .sector: 0.085
                case .miniSector: 0.024
                }
            }

            var maximumInterval: Double {
                switch self {
                case .lap: 0
                case .sector: 0.65
                case .miniSector: 0.16
                }
            }

            var fallbackHalfWidth: Double {
                switch self {
                case .lap: 0.24
                case .sector: 0.11
                case .miniSector: 0.055
                }
            }
        }

        let splits: [Int: [Split]]
        let reference: [Split]
        struct MiniAxisLabels: Sendable {
            struct Tick: Sendable {
                let x: Double
                let title: String
            }

            let ticks: [Tick]
            let minimumScale: Double
        }

        let miniLabels: (even: MiniAxisLabels, all: MiniAxisLabels)
        let rankPaths: [Resolution: [Int: RankPath]]
        let retirements: [Int: PositionHistory.Point]
    }

    private struct GridPosition: Decodable, Sendable {
        let driverNumber: Int
        let position: Int
    }

    private struct PositionLap: Sendable {
        let number: Int
        let finish: Date
        let duration: Double?
    }

    private struct LapCompletion: Decodable, Sendable {
        let driverNumber: Int
        let lapNumber: Int
        let date: String
        let lapDuration: Double?
    }

    private struct QualifyingMarker: Decodable, Sendable {
        let date: String
        let label: String?
    }

    @concurrent static func positionHistory(for session: Session, serverURL: URL,
                                            documents: [HomeFIADecisions.Document]) async throws -> PositionHistory {
        guard let scheduled = date(session.dateStart) else { throw URLError(.cannotParseResponse) }
        let query = sessionQuery(session)
        let qualifying = !session.usesFinishOrder
        async let positions = fetch([Position].self, "position", serverURL, query)
        async let laps = optional([Lap].self, "laps", serverURL, query)
        async let completions = optional([LapCompletion].self, "mini_sectors", serverURL,
                                         query + [URLQueryItem(name: "kind", value: "lap_complete")])
        async let drivers = optional([Driver].self, "drivers", serverURL, query)
        async let tyres = optional([TyreChange].self, "tyres", serverURL, query)
        async let pits = optional([PitEntry].self, "pit", serverURL, query)
        async let controls = optional([Control].self, "race_control", serverURL, query)
        async let stints: [TyreStint]? = session.filter == .race
            ? optional([TyreStint].self, "stints", serverURL, query) : nil
        async let grid: [GridPosition]? = session.filter == .race
            ? optional([GridPosition].self, "starting_grid", serverURL, query) : nil
        async let markers: [QualifyingMarker]? = qualifying
            ? optional([QualifyingMarker].self, "weather", serverURL, query + [URLQueryItem(name: "kind", value: "marker")])
            : nil
        let rows = try await positions
        let (lapRows, completionsRows, driverRows, tyreRows, pitRows, controlRows, stintRows, gridRows, markerRows) =
            await (laps, completions, drivers, tyres, pits, controls, stints, grid, markers)
        try Task.checkCancellation()

        let messages = controlRows ?? []
        let starts = messages.filter { $0.category == "SessionStatus" && $0.status == "Started" }
            .compactMap { $0.date.flatMap(date) }.filter { $0 >= scheduled.addingTimeInterval(-60) }.sorted()
        let firstPhase = (markerRows ?? []).first { $0.label == "Start Q1" }.flatMap { date($0.date) }
        let start = firstPhase ?? starts.first ?? scheduled
        let byDriver = Dictionary(grouping: rows.filter { $0.position > 0 }, by: \.driverNumber)
        let timelines = byDriver.mapValues { samples in
            samples.compactMap { row in date(row.date).map { (date: $0, rank: row.position) } }
                .sorted { $0.date < $1.date }
        }
        let finishByDriver = positionLaps(lapRows ?? [], completions: completionsRows ?? [], start: start)
        let lastLap = finishByDriver.values.flatMap { $0 }.map(\.number).max() ?? 0
        let recordedEnd = messages.filter { $0.category == "SessionStatus" && ["Finished", "Ends"].contains($0.status ?? "") }
            .compactMap { $0.date.flatMap(date) }.max()
        let latestPosition = timelines.values.compactMap { $0.last?.date }.max()
        let latestFinish = finishByDriver.values.compactMap { $0.last?.finish }.max()
        let observedEnd = max(recordedEnd ?? latestPosition ?? start, latestFinish ?? start)
        let endDate = observedEnd > start ? observedEnd : session.dateEnd.flatMap(date) ?? start
        let nominalEnd = qualifying ? max(1, endDate.timeIntervalSince(start) / 60) : Double(max(1, lastLap))
        let raceLeaders = Dictionary(grouping: finishByDriver.values.flatMap { $0 }, by: \.number)
            .compactMapValues { $0.map(\.finish).min() }
        let lapClock = PositionLapClock(leaders: raceLeaders, start: start)
        let latestMinute = (latestFinish?.timeIntervalSince(start) ?? 0) / 60
        let end = qualifying ? nominalEnd : max(nominalEnd, lapClock.coordinate(latestMinute) ?? 0)

        let roster = Dictionary(grouping: driverRows ?? [], by: \.driverNumber)
        let tyreGroups = Dictionary(grouping: tyreRows ?? [], by: \.driverNumber)
        let stintGroups = Dictionary(grouping: stintRows ?? [], by: \.driverNumber)
        let pitGroups = Dictionary(grouping: pitRows ?? [], by: \.driverNumber)
        let startingGrid = Dictionary(grouping: gridRows ?? [], by: \.driverNumber)
        let flags = positionFlags(PaceExclusions(messages, sessionStart: start).trackFlags,
                                  messages: messages, start: start, lapClock: lapClock,
                                  end: end, qualifying: qualifying)
        let unambiguousStarts = flags.contains { $0.state == .red } ? [] : starts
        let phases = qualifying ? qualifyingPhases(markerRows ?? [], starts: unambiguousStarts, start: start,
                                                   end: end, sprint: session.filter == .sprintQualifying) : []
        let timedLaps = validPositionLaps(finishByDriver, messages: messages,
                                          documents: documents, session: session.filter)
        let fastest = fastestPositionLaps(timedLaps)
        let penalties = positionPenalties(messages, documents: documents, laps: finishByDriver,
                                          session: session.filter, start: start, end: endDate)
        let qualifyingGaps = qualifying ? qualifyingPositionGaps(timedLaps, phases: phases, start: start) : []

        // Qualifying has no grid. Anchor the labels to the first archived order.
        let candidates = timelines.keys.compactMap { id -> (id: Int, rank: Int, hasGrid: Bool)? in
            guard let timeline = timelines[id], let first = timeline.first else { return nil }
            if let gridRank = startingGrid[id]?.first?.position, gridRank > 0 { return (id, gridRank, true) }
            return (id, timeline.last(where: { $0.date <= start })?.rank ?? first.rank, false)
        }.sorted {
            if $0.hasGrid != $1.hasGrid { return $0.hasGrid }
            return ($0.rank, $0.id) < ($1.rank, $1.id)
        }
        var occupied: Set<Int> = []
        var traces: [PositionHistory.Trace] = []
        for entry in candidates {
            var rank = entry.rank
            while !occupied.insert(rank).inserted { rank += 1 }
            let id = entry.id
            let completed = finishByDriver[id] ?? []
            let equipment = positionTyres(completed, tyres: tyreGroups[id] ?? [], stints: stintGroups[id] ?? [],
                                          pits: pitGroups[id] ?? [], start: start)
            let points = positionPoints(timelines[id] ?? [], laps: completed, rank: rank, tyres: equipment,
                                        fastest: fastest[id] ?? [], penalties: penalties[id] ?? [],
                                        leaders: raceLeaders, lapClock: lapClock, start: start, end: endDate,
                                        qualifying: qualifying)
            var timePoints = points
            if qualifying {
                timePoints = qualifyingTimePoints(points, id: id, snapshots: qualifyingGaps, phases: phases)
            }
            guard points.count > 1 else { continue }
            let driver = roster[id]?.first
            let playback = qualifying ? [] : racePositionPlayback(points)
            let updates: [PositionHistory.Point] = (timelines[id] ?? []).compactMap { stamp, rank in
                guard !qualifying, stamp > start,
                      let x = lapClock.coordinate(stamp.timeIntervalSince(start) / 60), x <= end else { return nil }
                return .init(x: x, rank: rank)
            }
            traces.append(.init(id: id, code: driver?.nameAcronym ?? "#\(id)", driver: driver,
                                points: points, timePoints: timePoints, racePlayback: playback,
                                positionUpdates: updates))
        }

        let ordered = traces.sorted { ($0.points.first?.rank ?? Int.max) < ($1.points.first?.rank ?? Int.max) }
        let playbackEnd = max(end, traces.compactMap { $0.racePlayback.last?.time }.max() ?? end)
        let guides = qualifying ? [] : raceLappingGuides(ordered, lapClock: lapClock,
                                                        finish: nominalEnd, end: end)
        let lappedFinish = qualifying ? [] : raceLappedFinish(ordered, finish: nominalEnd)
        let lastRank = ordered.compactMap { $0.points.map(\.rank).max() }.max() ?? 1
        let overview = Dictionary(uniqueKeysWithValues: ordered.map { trace in
            var points = Dictionary(uniqueKeysWithValues: trace.points.map { ($0.x, $0) })
            let end = trace.points.last?.x ?? 0
            for update in trace.positionUpdates where update.x <= end && points[update.x] == nil {
                points[update.x] = update
            }
            return (trace.id, points.values.sorted { $0.x < $1.x })
        })
        let anchors = Dictionary(uniqueKeysWithValues: ordered.map { trace in
            let markers = trace.points.filter { $0.lap != nil }.map {
                PositionDetails.RankVertex(x: $0.x, rank: Double($0.rank))
            }
            return (trace.id, markers)
        })
        let overviewRanks = positionRankPaths(overview, reference: [], resolutions: [.lap], anchorsByDriver: anchors)[.lap] ?? [:]
        return PositionHistory(traces: ordered, flags: flags, phases: phases, end: end,
                               nominalEnd: nominalEnd, playbackEnd: playbackEnd, lappingGuides: guides,
                               lappedFinish: lappedFinish, lastRank: lastRank, overviewRanks: overviewRanks,
                               isQualifying: qualifying,
                               start: start, lapClock: lapClock, laps: lapRows ?? [])
    }

    private struct PositionSplitKey: Hashable {
        let driver: Int
        let lap: Int
        let sector: Int
        let segment: Int?
    }

    private struct PositionSplitRecord {
        let x: Double
        let duration: Double?
        let fastest: Bool
    }

    @concurrent static func positionDetails(for session: Session, serverURL: URL,
                                            history: PositionHistory) async -> PositionDetails {
        let query = sessionQuery(session)
        async let segmentRows = optional([Segment].self, "mini_sectors", serverURL, query)
        async let statusRows: [TrackPresenceWire]? = history.isQualifying ? nil
            : optional([TrackPresenceWire].self, "driver_status", serverURL, query)
        let (events, status) = await (segmentRows, statusRows)
        let splits = positionSplits(events ?? [], history: history)
        let reference = positionSplitReference(splits, history: history)
        let statusByDriver = Dictionary(grouping: (status ?? []).filter { $0.retired != nil }, by: \.driverNumber)
        var paths: [Int: [PositionHistory.Point]] = [:]
        var retirements: [Int: PositionHistory.Point] = [:]
        for trace in history.traces {
            guard !history.isQualifying else {
                paths[trace.id] = trace.points
                continue
            }
            guard let last = trace.points.last else { continue }
            let row = statusByDriver[trace.id]?.max { $0.date < $1.date }
            let retiredX = row?.retired == true ? (row?.date).flatMap(date).flatMap { history.coordinate(at: $0) } : nil
            let end = retiredX.map { max(last.x, $0) } ?? last.x
            var points = Dictionary(uniqueKeysWithValues: trace.points.map { ($0.x, $0) })
            for update in trace.positionUpdates where update.x <= end && points[update.x] == nil {
                points[update.x] = update
            }
            if let x = retiredX, x >= last.x, x <= history.end {
                let rank = trace.positionUpdates.last { $0.x <= x }?.rank ?? last.rank
                let marker = PositionHistory.Point(x: x, rank: rank, gap: last.gap)
                points[x] = marker
                retirements[trace.id] = marker
            }
            paths[trace.id] = points.values.sorted { $0.x < $1.x }
        }
        let rankPaths = positionRankPaths(paths, reference: reference, resolutions: [.sector, .miniSector],
                                          anchorsByDriver: history.overviewRanks.mapValues(\.anchors), driverSplits: splits)
        let mini = reference.filter { $0.segment != nil }
        let even = mini.filter { (($0.segment ?? 0) + 1).isMultiple(of: 2) }
        let labels = (even: positionMiniAxisLabels(even), all: positionMiniAxisLabels(mini))
        return PositionDetails(splits: splits, reference: reference, miniLabels: labels,
                               rankPaths: rankPaths, retirements: retirements)
    }

    private static func positionMiniAxisLabels(_ splits: [PositionDetails.Split]) -> PositionDetails.MiniAxisLabels {
        var groups: [(x: Double, numbers: [Int])] = []
        for split in splits {
            guard let number = split.segment.map({ $0 + 1 }) else { continue }
            if let last = groups.last, split.x - last.x < 0.003 {
                if !last.numbers.contains(number) { groups[groups.count - 1].numbers.append(number) }
            } else {
                groups.append((split.x, [number]))
            }
        }
        let ticks = groups.map {
            PositionDetails.MiniAxisLabels.Tick(x: $0.x, title: $0.numbers.map { "M\($0)" }.joined(separator: "/"))
        }
        let minimum = zip(ticks, ticks.dropFirst()).map { a, b in
            let labelWidth = Double(a.title.count + b.title.count) * 2.2 + 5
            return labelWidth / (b.x - a.x)
        }.max() ?? 0
        return .init(ticks: ticks, minimumScale: minimum)
    }

    private static func positionRankPaths(_ paths: [Int: [PositionHistory.Point]],
                                          reference: [PositionDetails.Split],
                                          resolutions: [PositionDetails.Resolution],
                                          anchorsByDriver: [Int: [PositionDetails.RankVertex]],
                                          driverSplits: [Int: [PositionDetails.Split]] = [:])
    -> [PositionDetails.Resolution: [Int: PositionDetails.RankPath]] {
        let timestamps = Set(paths.values.flatMap { points -> [Double] in
            zip(points, points.dropFirst()).compactMap { a, b in a.rank == b.rank ? nil : b.x }
        }).sorted()
        // Reciprocal rank updates may arrive in adjacent packets. Keep their
        // transitions on the same timing interval.
        var matchingTimes: [Double: Double] = [:]
        var cluster = -Double.infinity
        for time in timestamps {
            if time - cluster > 0.012 { cluster = time }
            matchingTimes[time] = cluster
        }

        let anchors = Set(matchingTimes.values).sorted()
        return Dictionary(uniqueKeysWithValues: resolutions.map { resolution in
            let boundaries = reference.reduce(into: [Double]()) { values, split in
                guard resolution != .lap, resolution == .miniSector || split.segment == nil,
                      split.x - (values.last ?? -.infinity) >= 0.008 else { return }
                values.append(split.x)
            }
            let ranges = positionRankRanges(anchors, boundaries: boundaries, resolution: resolution)
            var ranked: [Int: PositionDetails.RankPath] = [:]
            for (driver, points) in paths {
                guard let first = points.first, let last = points.last else { continue }
                let splits = resolution == .lap ? [] : (driverSplits[driver] ?? []).filter {
                    resolution == .miniSector || $0.segment == nil
                }.map(\.x)
                let measuredBoundaries = Array(Set(splits + [first.x, last.x])).sorted()
                var changes: [PositionDetails.RankChange] = []
                for (a, b) in zip(points, points.dropFirst()) where a.rank != b.rank {
                    let x = matchingTimes[b.x] ?? b.x
                    let measured = splits.isEmpty ? nil : measuredRankRange(at: b.x, boundaries: measuredBoundaries,
                                                                              limit: resolution.maximumInterval)
                    guard let range = measured ?? ranges[x] else { continue }
                    let delta = Double(b.rank - a.rank)
                    changes.append(.init(event: b.x, start: range.lowerBound, end: range.upperBound,
                                         delta: delta, measured: measured == nil ? 0 : 1))
                }
                let initial = Double(first.rank)
                let anchors = anchorsByDriver[driver] ?? []
                let vertices = positionRankVertices(changes, initial: initial, start: first.x,
                                                    end: last.x, widthPerRank: resolution.minimumWidthPerRank, anchors: anchors)
                ranked[driver] = .init(initial: initial, start: first.x, end: last.x, changes: changes,
                                       anchors: anchors, vertices: vertices)
            }
            return (resolution, ranked)
        })
    }

    private static func measuredRankRange(at event: Double, boundaries: [Double],
                                          limit: Double) -> ClosedRange<Double>? {
        guard let upper = boundaries.firstIndex(where: { $0 >= event }), upper > 0 else { return nil }
        let end = boundaries[upper]
        let start = boundaries[upper - 1]
        guard end - start >= 0.001, end - start <= limit else { return nil }
        return start...end
    }

    private static func positionRankRanges(_ anchors: [Double], boundaries: [Double],
                                           resolution: PositionDetails.Resolution) -> [Double: ClosedRange<Double>] {
        var ranges: [Double: ClosedRange<Double>] = [:]
        for (index, x) in anchors.enumerated() {
            let upper = boundaries.firstIndex { $0 > x } ?? boundaries.count
            let base: ClosedRange<Double>
            if upper > 0, upper < boundaries.count, boundaries[upper] - boundaries[upper - 1] <= resolution.maximumInterval {
                base = boundaries[upper - 1]...boundaries[upper]
            } else {
                let half = resolution.fallbackHalfWidth
                base = max(0, x - half)...(x + half)
            }
            // Keep separate passes in the same interval distinct, while paired
            // changes in the same timing packet retain identical coordinates.
            let before = index > 0 && base.contains(anchors[index - 1])
                ? (anchors[index - 1] + x) / 2 : base.lowerBound
            let after = index + 1 < anchors.count && base.contains(anchors[index + 1])
                ? (x + anchors[index + 1]) / 2 : base.upperBound
            ranges[x] = before...after
        }
        return ranges
    }

    static func positionRankVertices(_ changes: [PositionDetails.RankChange], initial: Double,
                                     start: Double, end: Double, widthPerRank: Double,
                                     anchors: [PositionDetails.RankVertex])
    -> [PositionDetails.RankVertex] {
        var vertices: [PositionDetails.RankVertex] = []
        var origin = PositionDetails.RankVertex(x: start, rank: initial)
        let ordered = changes.sorted { $0.event < $1.event }
        var next = 0
        // Each recorded lap marker fixes the rank at its own crossing. An
        // exchange can be drawn diagonally only inside the adjoining laps.
        for anchor in anchors where anchor.x > start && anchor.x <= end {
            let first = next
            while next < ordered.count && ordered[next].event <= anchor.x { next += 1 }
            var local = Array(ordered[first..<next])
            let delta = anchor.rank - origin.rank - local.reduce(0) { $0 + $1.delta }
            if delta != 0 {
                let from = max(origin.x, anchor.x - abs(delta) * widthPerRank)
                local.append(.init(event: anchor.x, start: from, end: anchor.x, delta: delta, measured: 1))
            }
            let segment = positionRankSegment(local, initial: origin.rank, start: origin.x,
                                              end: anchor.x, widthPerRank: widthPerRank)
            vertices.append(contentsOf: segment.dropLast())
            origin = anchor
        }
        let tail = positionRankSegment(Array(ordered[next...]), initial: origin.rank, start: origin.x,
                                       end: end, widthPerRank: widthPerRank)
        vertices.append(contentsOf: tail)
        return vertices
    }

    private static func positionRankSegment(_ changes: [PositionDetails.RankChange], initial: Double,
                                            start: Double, end: Double, widthPerRank: Double)
    -> [PositionDetails.RankVertex] {
        guard end > start else { return [.init(x: start, rank: initial)] }
        var transitions: [(start: Double, end: Double, delta: Double, measured: Double)] = []
        let ordered = changes.sorted { $0.start + $0.end < $1.start + $1.end }
        for change in ordered {
            let desired = max(change.end - change.start, abs(change.delta) * widthPerRank * (1 - change.measured))
            let width = min(end - start, desired)
            let midpoint = (change.start + change.end) / 2
            let measuredStart = max(start, change.start)
            let measuredEnd = min(end, change.end)
            let locked = change.measured == 1 && measuredEnd > measuredStart
            let from = locked ? measuredStart : max(start, min(midpoint - width / 2, end - width))
            let to = locked ? measuredEnd : min(end, from + width)
            if let previous = transitions.last, previous.start == from, previous.end == to {
                transitions[transitions.count - 1].delta += change.delta
            } else {
                transitions.append((from, to, change.delta, change.measured))
            }
        }
        transitions.removeAll { $0.delta == 0 }

        // Keep measured pivots fixed. Only two fallback ranges can need to
        // share the space between them.
        var dividers: [Double] = [start]
        for (a, b) in zip(transitions, transitions.dropFirst()) {
            let centerA = (a.start + a.end) / 2
            let centerB = (b.start + b.end) / 2
            let boundary: Double
            if a.end <= b.start {
                boundary = (a.end + b.start) / 2
            } else if a.measured == 1 && b.measured < 1 && b.end > a.end {
                boundary = a.end
            } else if b.measured == 1 && a.measured < 1 && a.start < b.start {
                boundary = b.start
            } else {
                boundary = (centerA + centerB) / 2
            }
            dividers.append(max(dividers.last ?? start, min(end, boundary)))
        }
        dividers.append(end)

        var segments: [(start: Double, end: Double, delta: Double)] = []
        var pending = 0.0
        for (index, transition) in transitions.enumerated() {
            let from = min(dividers[index + 1], max(dividers[index], transition.start))
            let to = min(dividers[index + 1], max(from, transition.end))
            pending += transition.delta
            if to > from {
                segments.append((from, to, pending))
                pending = 0
            }
        }
        if pending != 0 && !segments.isEmpty { segments[segments.count - 1].delta += pending }

        var vertices: [PositionDetails.RankVertex] = [.init(x: start, rank: initial)]
        var rank = initial
        for segment in segments where segment.delta != 0 {
            if vertices.last?.x != segment.start { vertices.append(.init(x: segment.start, rank: rank)) }
            rank += segment.delta
            vertices.append(.init(x: segment.end, rank: rank))
        }
        if vertices.last?.x != end { vertices.append(.init(x: end, rank: rank)) }
        return vertices
    }

    private static func positionSplits(_ events: [Segment], history: PositionHistory)
    -> [Int: [PositionDetails.Split]] {
        var records: [PositionSplitKey: PositionSplitRecord] = [:]
        for event in events {
            guard event.lapNumber > 0, let sector = event.sectorNumber, (1...3).contains(sector),
                  let stamp = date(event.date), let x = history.coordinate(at: stamp), x <= history.end else { continue }
            let mini = event.kind == "segment"
            guard event.kind == "sector" || (mini && [2048, 2049, 2051].contains(event.status ?? 0)),
                  !mini || event.segmentIndex != nil else { continue }
            let key = PositionSplitKey(driver: event.driverNumber, lap: event.lapNumber,
                                       sector: sector, segment: mini ? event.segmentIndex : nil)
            let purple = mini ? event.status == 2051 : event.colour?.lowercased() == "purple"
            let old = records[key]
            records[key] = .init(x: min(old?.x ?? x, x), duration: event.sectorDuration ?? old?.duration,
                                 fastest: purple || old?.fastest == true)
        }
        let validLaps = history.laps.filter { $0.isDeleted != true && $0.isPitOutLap != true && $0.isPitInLap != true }
        for lap in validLaps {
            guard let start = lap.dateStart.flatMap(date) else { continue }
            var elapsed = 0.0
            for (index, split) in [lap.durationSector1, lap.durationSector2, lap.durationSector3].enumerated() {
                guard let split, split.isFinite, split > 0 else { break }
                elapsed += split
                let key = PositionSplitKey(driver: lap.driverNumber, lap: lap.lapNumber, sector: index + 1, segment: nil)
                guard records[key] == nil,
                      let x = history.coordinate(at: start.addingTimeInterval(elapsed)), x <= history.end else { continue }
                records[key] = .init(x: x, duration: split, fastest: false)
            }
        }
        var best: [Int: Double] = [:]
        var result: [Int: [PositionDetails.Split]] = [:]
        for (key, record) in records.sorted(by: { ($0.value.x, $0.key.driver) < ($1.value.x, $1.key.driver) }) {
            var fastest = record.fastest
            if key.segment == nil, let time = record.duration, time.isFinite, time > 0,
               time < best[key.sector, default: .infinity] {
                best[key.sector] = time
                fastest = true
            }
            result[key.driver, default: []].append(.init(x: record.x, lap: key.lap, sector: key.sector,
                                                         segment: key.segment, fastest: fastest))
        }
        return result
    }

    private static func positionSplitReference(_ splits: [Int: [PositionDetails.Split]], history: PositionHistory)
    -> [PositionDetails.Split] {
        if history.isQualifying {
            return splits.max { ($0.value.count, $0.key) < ($1.value.count, $1.key) }?.value ?? []
        }
        let byDriverAndLap = splits.mapValues { Dictionary(grouping: $0, by: \.lap) }
        var fastest: [Int: (driver: Int, x: Double)] = [:]
        for trace in history.traces {
            for point in trace.points {
                guard let lap = point.lap, lap > 0, byDriverAndLap[trace.id]?[lap] != nil,
                      point.x < (fastest[lap]?.x ?? .infinity) else { continue }
                fastest[lap] = (trace.id, point.x)
            }
        }
        return fastest.flatMap { lap, entry in byDriverAndLap[entry.driver]?[lap] ?? [] }.sorted { $0.x < $1.x }
    }

    private static func raceLappingGuides(_ traces: [PositionHistory.Trace], lapClock: PositionLapClock,
                                          finish: Double, end: Double) -> [PositionHistory.LappingGuide] {
        var groups: [Int: [PositionHistory.LappingGuide.Crossing]] = [:]
        for trace in traces {
            var recorded: Set<Int> = []
            for index in trace.points.indices.dropFirst() {
                let a = trace.points[index - 1]
                let b = trace.points[index]
                guard let firstLap = a.lap, firstLap > 0, let nextLap = b.lap,
                      nextLap == firstLap + 1, a.rank > 1, b.rank > 1 else { continue }
                let before = a.x - Double(firstLap)
                let after = b.x - Double(nextLap)
                let first = max(1, Int(floor(before + 1e-8)) + 1)
                let last = Int(floor(after + 1e-8))
                guard first <= last else { continue }
                for laps in first...last where !recorded.contains(laps) {
                    let fraction = min(1, max(0, (Double(laps) - before) / (after - before)))
                    let x = a.x + (b.x - a.x) * fraction
                    guard x <= finish else { continue }
                    let previous = trace.racePlayback[index - 1]
                    let next = trace.racePlayback[index]
                    let approach = lappingApproach(trace, crossing: x, segment: index, laps: laps, clock: lapClock)
                    let time = previous.playbackTime(toward: next, at: x)
                    groups[laps, default: []].append(.init(time: time, x: x, driver: trace.id,
                                                           approachTime: approach.time, approachX: approach.x))
                    recorded.insert(laps)
                }
            }
        }
        return groups.keys.sorted().map { laps in
            let crossings = (groups[laps] ?? []).sorted { $0.time < $1.time }
            let boundary = lappingBoundary(crossings, traces: traces, finish: finish, end: end)
            return .init(laps: laps, crossings: crossings, boundary: boundary)
        }
    }

    private static func lappingApproach(_ trace: PositionHistory.Trace, crossing: Double,
                                        segment: Int, laps: Int,
                                        clock: PositionLapClock) -> (time: Double, x: Double) {
        var index = segment
        var upper = crossing
        while true {
            let a = trace.points[index - 1]
            let b = trace.points[index]
            let lap = Double(a.lap ?? 0)
            // Estimate when the leader is 1.2 seconds from the same location
            // on the lap taking place one or more tours ahead.
            func gap(at x: Double) -> Double {
                let progress = lap + (x - a.x) / (b.x - a.x)
                return (clock.minute(at: progress + Double(laps)) - clock.minute(at: x)) * 60
            }
            let alreadyClose = gap(at: a.x) <= 1.2
            if alreadyClose, index > 2, let previousLap = trace.points[index - 2].lap,
               a.lap == previousLap + 1 {
                upper = a.x
                index -= 1
                continue
            }
            var lower = a.x
            if alreadyClose { upper = lower }
            for _ in 0..<20 {
                let x = (lower + upper) / 2
                if gap(at: x) > 1.2 { lower = x }
                else { upper = x }
            }
            let time = trace.racePlayback[index - 1].playbackTime(toward: trace.racePlayback[index], at: upper)
            return (time, upper)
        }
    }

    private static func lappingBoundary(_ crossings: [PositionHistory.LappingGuide.Crossing],
                                         traces: [PositionHistory.Trace], finish: Double,
                                         end: Double) -> [PositionHistory.LappingGuide.Boundary] {
        let startByDriver = Dictionary(uniqueKeysWithValues: crossings.map { ($0.driver, $0.x) })
        let members = traces.filter { startByDriver[$0.id] != nil }
        var knots = Set(crossings.map(\.x) + [end])
        for trace in members {
            guard let start = startByDriver[trace.id], let last = trace.points.last else { continue }
            knots.formUnion(trace.points.lazy.map(\.x).filter { $0 >= start })
            knots.insert(start.nextDown)
            if last.x < finish { knots.insert(last.x.nextUp) }
        }
        var result: [PositionHistory.LappingGuide.Boundary] = []
        for x in knots.sorted() {
            let positions = members.compactMap { trace -> (rank: Double, gap: Double)? in
                guard let start = startByDriver[trace.id], x >= start, let last = trace.points.last,
                      x <= last.x || last.x >= finish else { return nil }
                guard let index = trace.points.firstIndex(where: { $0.x >= x }), index > 0 else {
                    return (Double(last.rank), last.gap ?? 0)
                }
                let a = trace.points[index - 1]
                let b = trace.points[index]
                let progress = (x - a.x) / (b.x - a.x)
                let rank = Double(a.rank) + Double(b.rank - a.rank) * progress
                let gap = (a.gap ?? 0) + ((b.gap ?? 0) - (a.gap ?? 0)) * progress
                return (rank, gap)
            }
            if let first = positions.min(by: { $0.rank < $1.rank }) {
                result.append(.init(x: x, rank: max(1.5, first.rank - 0.5), gap: first.gap))
            } else if let previous = result.last {
                result.append(.init(x: x, rank: previous.rank, gap: previous.gap))
            }
        }
        // Carry the upper edge of the lapped group backward and forward at a
        // bounded slope. This anticipates a jump instead of drawing it at one x.
        var ranks = result.map(\.rank)
        var gaps = result.map(\.gap)
        for index in result.indices.dropFirst() {
            let width = result[index].x - result[index - 1].x
            ranks[index] = min(ranks[index], ranks[index - 1] + 2.0 * width)
            gaps[index] = min(gaps[index], gaps[index - 1] + 18.0 * width)
        }
        for index in result.indices.dropLast().reversed() {
            let width = result[index + 1].x - result[index].x
            ranks[index] = min(ranks[index], ranks[index + 1] + 2.0 * width)
            gaps[index] = min(gaps[index], gaps[index + 1] + 18.0 * width)
        }
        return result.indices.map { .init(x: result[$0].x, rank: ranks[$0], gap: gaps[$0]) }
    }

    private static func raceLappedFinish(_ traces: [PositionHistory.Trace],
                                        finish: Double) -> [PositionHistory.LappedFinish] {
        var firstRank: [Int: Int] = [:]
        for trace in traces {
            guard let last = trace.points.last, last.x >= finish - 1e-8, let lap = last.lap else { continue }
            let laps = Int(finish) - lap
            guard laps > 0 else { continue }
            firstRank[laps] = min(firstRank[laps] ?? last.rank, last.rank)
        }
        return firstRank.map { .init(rank: $0.value, laps: $0.key) }.sorted { $0.rank < $1.rank }
    }

    private static func racePositionPlayback(_ points: [PositionHistory.Point]) -> [PositionHistory.PlaybackSample] {
        guard let first = points.first else { return [] }
        var anchors: [(time: Double, x: Double)] = [(first.x, first.x)]
        for point in points.dropFirst() {
            guard let previous = anchors.last else { continue }
            let lap = Double(point.lap ?? 0)
            let lag = max(0, point.x - lap)
            // Keep the chart coordinates measured. Apply the lag only to the
            // animation clock, so growing gaps slow the head continuously.
            let delay = 2 * lag / (2 + lag)
            let minimumStep = (point.x - previous.x) * 0.65
            anchors.append((max(point.x + delay, previous.time + minimumStep), point.x))
        }
        let slopes = zip(anchors, anchors.dropFirst()).map { first, second in
            (second.x - first.x) / (second.time - first.time)
        }
        return anchors.enumerated().map { index, anchor in
            let before = index > 0 ? slopes[index - 1] : slopes.first ?? 1
            let after = index < slopes.count ? slopes[index] : before
            // A positive shared tangent keeps the interpolation monotone
            // without making the head stop and restart at each crossing.
            let speed = 2 * before * after / (before + after)
            return .init(time: anchor.time, x: anchor.x, speed: speed)
        }
    }

    private static func positionLaps(_ laps: [Lap], completions: [LapCompletion], start: Date) -> [Int: [PositionLap]] {
        let completed = Dictionary(grouping: completions, by: \.driverNumber)
        let raw = Dictionary(grouping: laps, by: \.driverNumber)
        var result: [Int: [PositionLap]] = [:]
        for id in Set(raw.keys).union(completed.keys) {
            let entries = (raw[id] ?? []).sorted { $0.lapNumber < $1.lapNumber }
            let rawByLap = Dictionary(grouping: entries, by: \.lapNumber)
            var finishes: [Int: PositionLap] = [:]
            for event in completed[id] ?? [] {
                guard event.lapNumber > 0, let finish = date(event.date), finish >= start else { continue }
                let lap = rawByLap[event.lapNumber]?.last
                let valid = lap?.isDeleted != true && lap?.isPitOutLap != true && lap?.isPitInLap != true
                let duration = valid ? lap?.lapDuration ?? event.lapDuration : nil
                finishes[event.lapNumber] = PositionLap(number: event.lapNumber, finish: finish, duration: duration)
            }
            for (index, lap) in entries.enumerated() where lap.lapNumber > 0 && finishes[lap.lapNumber] == nil {
                var finish = lap.dateStart.flatMap(date).flatMap { begin in
                    lap.lapDuration.map { begin.addingTimeInterval($0) }
                }
                if finish == nil, index + 1 < entries.count, entries[index + 1].lapNumber == lap.lapNumber + 1 {
                    finish = entries[index + 1].dateStart.flatMap(date)
                }
                guard let finish, finish >= start else { continue }
                let valid = lap.isDeleted != true && lap.isPitOutLap != true && lap.isPitInLap != true
                finishes[lap.lapNumber] = PositionLap(number: lap.lapNumber, finish: finish,
                                                      duration: valid ? lap.lapDuration : nil)
            }
            result[id] = finishes.values.sorted { $0.number < $1.number }
        }
        return result
    }

    private static func validPositionLaps(_ laps: [Int: [PositionLap]], messages: [Control],
                                           documents: [HomeFIADecisions.Document],
                                           session: HomeFIADecisions.Session) -> [(id: Int, lap: PositionLap)] {
        let notices = messages.compactMap { message -> (Int, Double)? in
            guard message.message.localizedCaseInsensitiveContains("deleted"),
                  message.message.localizedCaseInsensitiveContains("lap"),
                  let id = message.driverNumber ?? Int(capture(#"(?i)\bcar\s+(\d+)\b"#, message.message) ?? ""),
                  let time = capture(#"\b(\d{1,2}:\d{2}\.\d{3})\b"#, message.message),
                  let seconds = lapSeconds(time) else { return nil }
            return (id, seconds)
        }
        let fia = documents.filter { $0.kind == "deleted_lap_times" && $0.session == session }
            .flatMap { $0.data.entries ?? [] }
        let ordered = laps.flatMap { id, entries in entries.map { (id: id, lap: $0) } }
            .sorted { ($0.lap.finish, $0.id) < ($1.lap.finish, $1.id) }
        return ordered.filter { id, lap in
            guard let time = lap.duration, time.isFinite, time > 0 else { return false }
            return !notices.contains { $0.0 == id && abs($0.1 - time) < 0.001 }
                && !fia.contains { entry in
                    guard entry.carNumber == id else { return false }
                    return entry.lapNumber == lap.number
                        || (entry.lapTime.flatMap(lapSeconds).map { abs($0 - time) < 0.001 } ?? false)
                }
        }
    }

    private static func fastestPositionLaps(_ laps: [(id: Int, lap: PositionLap)]) -> [Int: Set<Int>] {
        var best = Double.infinity
        var records: [Int: Set<Int>] = [:]
        for (id, lap) in laps {
            guard let time = lap.duration, time < best else { continue }
            best = time
            records[id, default: []].insert(lap.number)
        }
        return records
    }

    private struct QualifyingGap {
        let x: Double
        let phaseStart: Double
        let gaps: [Int: Double]
    }

    private static func qualifyingPositionGaps(_ laps: [(id: Int, lap: PositionLap)],
                                               phases: [PositionHistory.Phase], start: Date) -> [QualifyingGap] {
        var best: [Int: Double] = [:]
        var phaseStart = 0.0
        var snapshots: [QualifyingGap] = []
        for (id, lap) in laps {
            guard let duration = lap.duration else { continue }
            let x = lap.finish.timeIntervalSince(start) / 60
            let currentPhase = phases.last { $0.start <= x }?.start ?? 0
            if currentPhase != phaseStart {
                phaseStart = currentPhase
                best.removeAll()
            }
            guard duration < best[id, default: .infinity] else { continue }
            best[id] = duration
            let lead = best.values.min() ?? duration
            snapshots.append(.init(x: x, phaseStart: phaseStart, gaps: best.mapValues { $0 - lead }))
        }
        return snapshots
    }

    private static func qualifyingTimePoints(_ points: [PositionHistory.Point], id: Int,
                                             snapshots: [QualifyingGap],
                                             phases: [PositionHistory.Phase]) -> [PositionHistory.Point] {
        var events: [Double: PositionHistory.Point] = [:]
        for snapshot in snapshots {
            guard let gap = snapshot.gaps[id] else { continue }
            events[snapshot.x] = .init(x: snapshot.x, rank: 1, gap: gap)
        }
        for point in points where point.lap != nil || point.penalised {
            let phaseStart = phases.last { $0.start <= point.x }?.start ?? 0
            guard let snapshot = snapshots.last(where: { $0.x <= point.x }),
                  snapshot.phaseStart == phaseStart, let gap = snapshot.gaps[id] else { continue }
            var timed = point
            timed.gap = gap
            events[timed.x] = timed
        }
        for phase in phases where phase.start > 0 {
            events[phase.start] = .init(x: phase.start, rank: 1)
        }
        return events.values.sorted { $0.x < $1.x }
    }

    private static func positionPenalties(_ messages: [Control], documents: [HomeFIADecisions.Document],
                                          laps: [Int: [PositionLap]], session: HomeFIADecisions.Session,
                                          start: Date, end: Date) -> [Int: Set<Int>] {
        var result: [Int: Set<Int>] = [:]
        let sanction = #"(?i)\b(?:\d+(?:\.\d+)?\s*(?:[-–]\s*)?(?:seconds?|secs?|s)\s+(?:time\s+)?penalt(?:y|ies)|time penalty|drive[- ]through(?: penalty)?|stop(?:[- ](?:and[- ]|&[- ]?)|/)go(?: penalty)?|grid (?:drop|penalty)|disqualified|disqualification)\b"#
        let excluded = #"(?i)\b(?:investigat\w*|noted|no further action|no penalty|served|serving|withdrawn|rescinded|summon\w*|will be reviewed|may be applied)\b"#
        for message in messages {
            guard message.message.range(of: sanction, options: .regularExpression) != nil,
                  message.message.range(of: excluded, options: .regularExpression) == nil,
                  let stamp = message.date.flatMap(date), stamp >= start, stamp <= end else { continue }
            let car = capture(#"(?i)\bcar\s+(\d+)\b"#, message.message).flatMap(Int.init)
            guard let id = message.driverNumber ?? car,
                  let lap = laps[id]?.first(where: { $0.finish >= stamp }) else { continue }
            result[id, default: []].insert(lap.number)
        }
        let carsWithAnnouncements = Set(result.keys)
        for document in documents where document.session == session && document.outcome == .driverPenalty {
            let data = document.data
            guard let id = data.carNumber, !carsWithAnnouncements.contains(id) else { continue }
            let explicitLap = data.entries?.first { $0.carNumber == id && $0.lapNumber != nil }?.lapNumber
            let incidentLap = capture(#"(?i)\b(?:on|during|at)\s+lap\s+(\d+)\b"#, data.fact ?? "").flatMap(Int.init)
            guard let lap = explicitLap ?? incidentLap, laps[id]?.contains(where: { $0.number == lap }) == true else { continue }
            result[id, default: []].insert(lap)
        }
        return result
    }

    private static func positionTyres(_ laps: [PositionLap], tyres: [TyreChange], stints: [TyreStint],
                                      pits: [PitEntry], start: Date) -> [Int: String] {
        let known = stints.compactMap { stint -> (lap: Int, compound: String)? in
            guard let lap = stint.lapStart, let compound = positionCompound(stint.compound) else { return nil }
            return (max(0, lap - 1), compound)
        }
        var marks: [Int: String] = [:]
        for mark in known { marks[mark.lap] = mark.compound }

        let timeline = tyres.compactMap { tyre -> (date: Date, compound: String, stint: Int?)? in
            guard let stamp = date(tyre.date), let compound = positionCompound(tyre.compound) else { return nil }
            return (stamp, compound, tyre.stintNumber)
        }.sorted { $0.date < $1.date }
        let firstFinish = laps.first?.finish ?? start
        if marks[0] == nil {
            let initial = timeline.last { $0.date <= start } ?? timeline.first { $0.date <= firstFinish }
            marks[0] = initial?.compound
        }
        let visits = pits.compactMap { pit -> (date: Date, lap: Int?)? in
            guard let stamp = date(pit.date), stamp >= start else { return nil }
            return (stamp, pit.lapNumber)
        }.sorted { $0.date < $1.date }
        for (index, visit) in visits.enumerated() {
            let pit = visit.date
            let lapNumber = visit.lap ?? laps.first(where: { $0.finish >= pit.addingTimeInterval(-2) })?.number
            guard let lapNumber, lapNumber > 0, marks[lapNumber] == nil else { continue }
            let nextVisit = index + 1 < visits.count ? visits[index + 1].date : .distantFuture
            let nextFinish = laps.first { $0.number > lapNumber }?.finish ?? pit.addingTimeInterval(180)
            let cutoff = min(nextVisit, nextFinish)
            let lower = pit.addingTimeInterval(-2)
            let previous = timeline.last { $0.date < lower }
            let fitted = timeline.first {
                $0.date >= lower && $0.date <= cutoff && ($0.compound != previous?.compound
                    || ($0.stint != nil && $0.stint != previous?.stint))
            }
            if let fitted { marks[lapNumber] = fitted.compound }
        }
        return marks
    }

    private static func positionCompound(_ value: String) -> String? {
        let compound = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return ["", "UNKNOWN", "UNDEFINED"].contains(compound) ? nil : compound
    }

    private static func positionPoints(_ timeline: [(date: Date, rank: Int)], laps: [PositionLap], rank: Int,
                                       tyres: [Int: String], fastest: Set<Int>, penalties: Set<Int>,
                                       leaders: [Int: Date], lapClock: PositionLapClock,
                                       start: Date, end: Date, qualifying: Bool) -> [PositionHistory.Point] {
        var points = [PositionHistory.Point(x: 0, rank: rank, tyre: tyres[0], gap: 0, lap: 0)]
        if qualifying {
            points += timeline.filter { $0.date > start && $0.date <= end }.map {
                PositionHistory.Point(x: $0.date.timeIntervalSince(start) / 60, rank: $0.rank)
            }
        }
        for lap in laps {
            guard let position = timeline.last(where: { $0.date <= lap.finish })?.rank else { continue }
            let minute = lap.finish.timeIntervalSince(start) / 60
            let x = qualifying ? minute : lapClock.coordinate(minute) ?? Double(lap.number)
            guard x > 0 else { continue }
            let gap = leaders[lap.number].map { max(0, lap.finish.timeIntervalSince($0)) }
            points.append(.init(x: x, rank: position, tyre: tyres[lap.number], fastest: fastest.contains(lap.number),
                                penalised: penalties.contains(lap.number), gap: gap, lap: lap.number))
        }
        // A timed lap and a position update can share a timestamp.
        var unique: [Double: PositionHistory.Point] = [:]
        for point in points { unique[point.x] = point }
        return unique.values.sorted { $0.x < $1.x }
    }

    private static func qualifyingPhases(_ markers: [QualifyingMarker], starts: [Date], start: Date,
                                         end: Double, sprint: Bool) -> [PositionHistory.Phase] {
        let explicit: [(Int, Date)] = (1...3).compactMap { part in
            guard let marker = markers.first(where: { $0.label == "Start Q\(part)" }),
                  let stamp = date(marker.date) else { return nil }
            return (part, stamp)
        }
        // SessionStatus can repeat Started after a red flag, so use it only
        // when all three starts are available and there is no explicit marker.
        let uniqueStarts = Array(Set(starts)).sorted()
        let boundaries = explicit.isEmpty && uniqueStarts.count == 3
            ? uniqueStarts.enumerated().map { ($0.offset + 1, $0.element) } : explicit
        return boundaries.enumerated().compactMap { index, boundary in
            let from = max(0, boundary.1.timeIntervalSince(start) / 60)
            let until = markers.first { $0.label == "End Q\(boundary.0)" && (date($0.date) ?? .distantPast) > boundary.1 }
                .flatMap { date($0.date) }
            let next = index + 1 < boundaries.count ? boundaries[index + 1].1 : nil
            let finish = min(end, (until ?? next).map { $0.timeIntervalSince(start) / 60 } ?? end)
            guard finish > from else { return nil }
            return .init(start: from, end: finish, title: "\(sprint ? "SQ" : "Q")\(boundary.0)")
        }
    }

    struct PositionLapClock: Sendable {
        private let crossings: [(minute: Double, lap: Double)]

        init(leaders: [Int: Date], start: Date) {
            var ordered: [(minute: Double, lap: Double)] = [(0, 0)]
            for lap in leaders.keys.sorted() {
                guard let finish = leaders[lap] else { continue }
                let minute = finish.timeIntervalSince(start) / 60
                if minute > (ordered.last?.minute ?? 0) { ordered.append((minute, Double(lap))) }
            }
            crossings = ordered
        }

        // Convert the session clock to fractions of the leader's laps. Beyond the
        // chequered flag, extend the last lap's scale for cars still finishing.
        func minute(at lap: Double) -> Double {
            guard lap > 0, crossings.count > 1 else { return 0 }
            let end = crossings.firstIndex { $0.lap >= lap } ?? crossings.count - 1
            let first = crossings[end - 1]
            let second = crossings[end]
            let fraction = (lap - first.lap) / (second.lap - first.lap)
            return first.minute + (second.minute - first.minute) * fraction
        }

        func coordinate(_ minute: Double) -> Double? {
            if minute <= 0 { return 0 }
            guard crossings.count > 1 else { return nil }
            let end = crossings.firstIndex { $0.minute >= minute } ?? crossings.count - 1
            let first = crossings[end - 1]
            let second = crossings[end]
            let fraction = (minute - first.minute) / (second.minute - first.minute)
            return first.lap + (second.lap - first.lap) * fraction
        }
    }

    private static func positionFlags(_ samples: [TrackFlagSample], messages: [Control], start: Date,
                                      lapClock: PositionLapClock, end: Double,
                                      qualifying: Bool) -> [PositionHistory.Flag] {
        func coordinate(_ minute: Double) -> Double {
            let value = qualifying ? minute : lapClock.coordinate(minute) ?? end
            return min(end, max(0, value))
        }
        let scope = positionFlagScopes(messages, start: start)
        let times = Set(samples.map(\.minute) + scope.map(\.minute)).sorted()
        var flags: [PositionHistory.Flag] = []
        for (index, minute) in times.enumerated() {
            guard let state = samples.last(where: { $0.minute <= minute })?.flag,
                  [.yellow, .doubleYellow, .red, .safetyCar, .virtualSafetyCar].contains(state) else { continue }
            let from = coordinate(minute)
            let to = index + 1 < times.count ? coordinate(times[index + 1]) : end
            guard to > from else { continue }
            let zones = state == .yellow || state == .doubleYellow
                ? scope.last(where: { $0.minute <= minute })?.zones.filter(\.timed) ?? [] : []
            if let last = flags.last, last.state == state, last.zones == zones, last.end == from {
                flags[flags.count - 1] = .init(start: last.start, end: to, state: state, zones: zones)
            } else {
                flags.append(.init(start: from, end: to, state: state, zones: zones))
            }
        }
        return flags
    }

    private static func positionFlagScopes(_ messages: [Control], start: Date)
    -> [(minute: Double, zones: [PositionHistory.FlagZone])] {
        let ordered = messages.enumerated().compactMap { index, row -> (Date, Int, Control)? in
            row.date.flatMap(date).map { ($0, index, row) }
        }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        var sectors: Set<PositionHistory.FlagZone> = []
        var trackYellow = false
        var result: [(minute: Double, zones: [PositionHistory.FlagZone])] = []
        for (date, _, row) in ordered {
            let flag = row.flag?.uppercased() ?? ""
            let isYellow = flag == "YELLOW" || flag == "DOUBLE YELLOW"
            let scope = row.scope?.uppercased()
            let category = row.category?.uppercased()
            let status = row.status?.uppercased() ?? ""
            let text = row.message.uppercased()
            if category == "SESSIONSTATUS" && ["STARTED", "FINISHED", "FINALISED", "ENDS"].contains(status) {
                sectors.removeAll()
                trackYellow = false
            } else if category == "FLAG", !text.contains("PIT EXIT") {
                if scope == "SECTOR" || scope == "TIMINGSECTOR", let sector = row.sector {
                    let timed = (1...3).contains(sector)
                        && (scope == "TIMINGSECTOR" || text.contains("TIMING SECTOR"))
                    let zone = PositionHistory.FlagZone(number: sector, timed: timed)
                    if isYellow { sectors.insert(zone) }
                    if flag == "CLEAR" || flag == "GREEN" { sectors.remove(zone) }
                } else if scope == "TRACK", text != "TRACK STATUS TRANSITION" {
                    if isYellow && !text.hasSuffix(" - TRACK STATUS") { trackYellow = true }
                    if ["CLEAR", "GREEN", "CHEQUERED"].contains(flag) {
                        sectors.removeAll()
                        trackYellow = false
                    }
                }
            }
            let zones = trackYellow ? [] : sectors.sorted {
                if $0.timed != $1.timed { return $0.timed }
                return $0.number < $1.number
            }
            if (result.last?.zones ?? []) != zones {
                result.append((date.timeIntervalSince(start) / 60, zones))
            }
        }
        return result
    }

    @concurrent static func lapTimes(for session: Session, serverURL: URL,
                                     onDrivers: @MainActor @Sendable ([Driver]) -> Void) async throws -> LapTimeChartData {
        guard let start = date(session.dateStart) else { throw URLError(.cannotParseResponse) }
        let query = sessionQuery(session)
        async let lapRows = fetch([Lap].self, "laps", serverURL, query)
        async let driverRows = optional([Driver].self, "drivers", serverURL, query)
        async let tyres = optional([TyreChange].self, "tyres", serverURL, query)
        async let pit = optional([PitEntry].self, "pit", serverURL, query)
        async let controls = optional([Control].self, "race_control", serverURL, query)
        async let stints: [TyreStint]? = session.usesFinishOrder
            ? optional([TyreStint].self, "stints", serverURL, query) : nil
        let drivers = await driverRows ?? []
        try Task.checkCancellation()
        await onDrivers(drivers)
        let (laps, tyreRows, pitRows, messages, stintRows) =
            try await (lapRows, tyres, pit, controls, stints)
        try Task.checkCancellation()

        let statuses = (messages ?? []).filter { $0.category == "SessionStatus" }
        let actualStart = statuses.filter { $0.status == "Started" }
            .compactMap { $0.date.flatMap(date) }.filter { $0 >= start }.min() ?? start
        let actualEnd = statuses.filter { $0.status == "Finished" || $0.status == "Ends" }
            .compactMap { $0.date.flatMap(date) }.filter { $0 > actualStart }.max()
        let roster = Dictionary(grouping: drivers, by: \.driverNumber)
        let byDriver = Dictionary(grouping: laps, by: \.driverNumber)
        let tyresByDriver = Dictionary(grouping: tyreRows ?? [], by: \.driverNumber)
        let pitsByDriver = Dictionary(grouping: pitRows ?? [], by: \.driverNumber)
        let stintsByDriver = Dictionary(grouping: stintRows ?? [], by: \.driverNumber)
        let exclusions = PaceExclusions(messages ?? [], sessionStart: actualStart)

        let candidates = byDriver.mapValues { laps in
            guard let number = laps.first?.driverNumber else { return [LapTimeSeries.Point]() }
            return lapTimePoints(laps, start: actualStart, tyres: tyresByDriver[number] ?? [],
                                 pits: pitsByDriver[number] ?? [], stints: stintsByDriver[number] ?? [],
                                 exclusions: exclusions)
        }
        let sessionBest = candidates.values.flatMap { $0 }.map(\.duration).min() ?? .infinity
        let tolerance = session.usesFinishOrder ? 1.07 : 1.05
        let series = Set(candidates.keys).union(roster.keys).sorted().map { number in
            let points = candidates[number] ?? []
            let driverBest = points.map(\.duration).min() ?? .infinity
            let limit = min(driverBest * tolerance, sessionBest * 1.15)
            return LapTimeSeries(id: number, driver: roster[number]?.first,
                                 points: points.filter { $0.duration <= limit })
        }
        let lastLap = series.flatMap(\.points).map(\.minute).max() ?? 0
        let endMinute = max(lastLap, (actualEnd?.timeIntervalSince(actualStart) ?? 0) / 60)
        let boundaries = pitWindowBoundaries(pitsByDriver, start: actualStart, endMinute: endMinute)
        return LapTimeChartData(series: series, sessionStart: actualStart, endMinute: endMinute,
                                pitWindowBoundaries: boundaries,
                                raceControlAvailable: !(messages?.isEmpty ?? true),
                                trackFlags: exclusions.trackFlags)
    }

    @concurrent static func lapChartWeather(for session: Session, serverURL: URL, start: Date,
                                            endMinute: Double) async throws -> [HomeLapWeatherBand] {
        let rows = try await fetch([WeatherObservation].self, "weather", serverURL, sessionQuery(session))
        let observations = rows.compactMap { row -> (minute: Double, row: WeatherObservation)? in
            guard row.kind == "weather", let stamp = date(row.date) else { return nil }
            let minute = stamp.timeIntervalSince(start) / 60
            guard minute < endMinute else { return nil }
            return (minute, row)
        }.sorted { $0.minute < $1.minute }

        return HomeLapWeatherBand.Metric.allCases.compactMap { metric in
            let samples = observations.compactMap { observation -> HomeLapWeatherBand.Sample? in
                let value: Double?
                switch metric {
                case .air: value = observation.row.airTemperature
                case .track: value = observation.row.trackTemperature
                case .rain: value = observation.row.rainfall
                case .wind: value = observation.row.windSpeed
                }
                guard let value, value.isFinite else { return nil }
                return HomeLapWeatherBand.Sample(minute: observation.minute, value: value)
            }
            // Keep the last pre-session reading as the initial state.
            let segments = samples.enumerated().compactMap { index, sample -> HomeLapWeatherBand.Segment? in
                let next = index + 1 < samples.count ? samples[index + 1].minute : endMinute
                let from = max(0, sample.minute)
                let to = min(endMinute, next, sample.minute + 5)
                guard to > from else { return nil }
                return HomeLapWeatherBand.Segment(start: from, end: to, value: sample.value)
            }
            guard let minValue = segments.map(\.value).min(), let maxValue = segments.map(\.value).max() else {
                return nil
            }
            return HomeLapWeatherBand(metric: metric, segments: segments, range: minValue...maxValue)
        }
    }

    private static func pitWindowBoundaries(_ pitsByDriver: [Int: [PitEntry]], start: Date,
                                            endMinute: Double) -> [Double] {
        let stops = pitsByDriver.values.map { rows in
            Set(rows.compactMap { row in
                date(row.date).map { $0.timeIntervalSince(start) / 60 }
            }).filter { $0 > 0 && $0 < endMinute }.sorted()
        }
        var boundaries: [Double] = []
        for index in 0..<2 {
            let times = stops.compactMap { $0.indices.contains(index) ? $0[index] : nil }.sorted()
            guard !times.isEmpty else { break }
            let middle = times.count / 2
            let median = (times[(times.count - 1) / 2] + times[middle]) / 2
            guard median > (boundaries.last ?? 0) else { break }
            boundaries.append(median)
        }
        return boundaries
    }

    private static func lapTimePoints(_ laps: [Lap], start: Date, tyres: [TyreChange],
                                      pits: [PitEntry], stints: [TyreStint],
                                      exclusions: PaceExclusions) -> [LapTimeSeries.Point] {
        let tyreDates = tyres.compactMap { tyre in date(tyre.date).map { ($0, tyre) } }.sorted { $0.0 < $1.0 }
        let pitDates = pits.compactMap { date($0.date) }.sorted()
        var pitIndex = 0
        var tyreIndex = 0
        var run = 0
        var previousStint: Int?
        var previousCompound: String?
        var lastRecordedRun: Int?
        var recordedStint = 0
        var result: [LapTimeSeries.Point] = []
        for lap in laps.sorted(by: { $0.lapNumber < $1.lapNumber }) {
            if lap.isPitOutLap == true { run += 1 }
            guard let duration = lap.lapDuration, duration.isFinite, duration > 0,
                  let lapStart = lap.dateStart.flatMap(date) else { continue }
            let finish = lapStart.addingTimeInterval(duration)
            let minute = finish.timeIntervalSince(start) / 60
            guard minute.isFinite, minute >= 0 else { continue }
            while pitDates.indices.contains(pitIndex), pitDates[pitIndex] <= lapStart {
                run += 1
                pitIndex += 1
            }

            let midpoint = lapStart.addingTimeInterval(duration / 2)
            while tyreDates.indices.contains(tyreIndex), tyreDates[tyreIndex].0 <= midpoint { tyreIndex += 1 }
            let timedTyre = tyreIndex > 0 ? tyreDates[tyreIndex - 1].1 : nil
            let lapStint = stints.first {
                guard let first = $0.lapStart, let last = $0.lapEnd else { return false }
                return first <= lap.lapNumber && lap.lapNumber <= last
            }
            let stint = lapStint?.stintNumber ?? timedTyre?.stintNumber
            let rawCompound = (lapStint?.compound ?? timedTyre?.compound)?.trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            let compound = ["UNKNOWN", "UNDEFINED", ""].contains(rawCompound ?? "") ? nil : rawCompound
            if let stint, let previousStint, stint != previousStint { run += 1 }
            if let compound, let previousCompound, compound != previousCompound { run += 1 }
            previousStint = stint ?? previousStint
            previousCompound = compound ?? previousCompound

            let enteredPit = pitDates.indices.contains(pitIndex) && pitDates[pitIndex] < finish
            if lap.isPitInLap == true { run += 1 }
            guard !enteredPit, lap.isPitOutLap != true, lap.isPitInLap != true, lap.isDeleted != true else { continue }
            guard !exclusions.affects(driver: lap.driverNumber, from: lapStart, to: finish) else { continue }
            if lastRecordedRun != run {
                recordedStint += 1
                lastRecordedRun = run
            }
            let initialAge = lapStint?.tyreAgeAtStart ?? timedTyre?.tyreAgeAtStart
            let fresh = initialAge.map { $0 == 0 } ?? timedTyre?.isNew
            result.append(LapTimeSeries.Point(minute: minute, duration: duration, stint: recordedStint,
                                             compound: compound, lapNumber: lap.lapNumber, freshTyres: fresh))
        }
        return result
    }

    @concurrent static func trace(for row: Row, session: Session, serverURL: URL) async throws -> Trace {
        guard let lap = row.best, let start = lap.dateStart.flatMap(date),
              let duration = lap.lapDuration, duration > 0, duration < 3600 - circuitComparisonLeadIn - 4 else {
            throw URLError(.cannotParseResponse)
        }
        let query = sessionQuery(session) + [
            URLQueryItem(name: "driver_number", value: String(row.id)),
            URLQueryItem(name: "date>", value: timestamp(start.addingTimeInterval(-circuitComparisonLeadIn - 2))),
            URLQueryItem(name: "date<" + timestamp(start.addingTimeInterval(duration + 2)), value: nil)
        ]
        async let location = fetch([Location].self, "location", serverURL, query)
        async let telemetry = optional([Telemetry].self, "car_data", serverURL, query)
        let (locations, channels) = try await (location, telemetry)
        let positions = samples(locations, start: start, date: \.date) {
            CGPoint(x: $0.x, y: $0.y)
        }
        let timedLap = positions.filter { $0.time >= -0.5 && $0.time <= duration + 0.5 }
        // Require a driven lap and continuous GPS across it. Pre-roll may be partial.
        guard timedLap.count >= 3, let first = timedLap.first, let last = timedLap.last,
              first.time <= 0.5, last.time >= duration - 0.5,
              zip(timedLap, timedLap.dropFirst()).allSatisfy({ $1.time - $0.time <= 2 }),
              timedLap.contains(where: { hypot($0.value.x - first.value.x, $0.value.y - first.value.y) > 100 }) else {
            throw URLError(.dataNotAllowed)
        }
        return Trace(driver: row, duration: duration, positions: positions,
                     telemetry: samples(channels ?? [], start: start, date: \.date) { $0 })
    }

    static func segments(for session: Session, serverURL: URL) async -> [Segment] {
        await optional([Segment].self, "mini_sectors", serverURL, sessionQuery(session)) ?? []
    }

    private static func samples<Input, Value: Sendable>(
        _ rows: [Input], start: Date, date dateKey: KeyPath<Input, String>, value: (Input) -> Value
    ) -> [Sample<Value>] {
        rows.compactMap { row in
            date(row[keyPath: dateKey]).map { Sample(time: $0.timeIntervalSince(start), value: value(row)) }
        }.sorted { $0.time < $1.time }
    }

    private static func sampleIndex<Value>(_ samples: [Sample<Value>], at time: Double) -> Int {
        var low = 0
        var high = samples.count
        while low < high {
            let middle = (low + high) / 2
            if samples[middle].time <= time { low = middle + 1 } else { high = middle }
        }
        return max(0, low - 1)
    }

    static func date(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    private static func timestamp(_ value: Date) -> String {
        Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(value)
    }

    private static func lapSeconds(_ value: String) -> Double? {
        let parts = value.split(separator: ":")
        guard parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]) else { return nil }
        return minutes * 60 + seconds
    }

    static func formatted(_ value: Double) -> String {
        let milliseconds = Int((max(0, value) * 1000).rounded())
        return String(format: "%d:%02d.%03d", milliseconds / 60000, milliseconds / 1000 % 60, milliseconds % 1000)
    }

    private static func capture(_ pattern: String, _ value: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let range = Range(match.range(at: 1), in: value) else { return nil }
        return String(value[range])
    }

    private static func sessionQuery(_ session: Session) -> [URLQueryItem] {
        [URLQueryItem(name: "session_key", value: String(session.sessionKey))]
    }

    private static func optional<Value: Decodable & Sendable>(
        _ type: Value.Type, _ route: String, _ server: URL, _ query: [URLQueryItem]
    ) async -> Value? {
        try? await fetch(type, route, server, query)
    }

    private static func fetch<Value: Decodable & Sendable>(
        _ type: Value.Type, _ route: String, _ server: URL, _ query: [URLQueryItem]
    ) async throws -> Value {
        var parts = URLComponents(url: server.appendingPathComponent("v1/" + route), resolvingAgainstBaseURL: false)
        parts?.queryItems = query
        guard let url = parts?.url else { throw URLError(.badURL) }
        for attempt in 0..<5 {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 202 && attempt < 4 {
                let retry = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 1
                try await Task.sleep(for: .seconds(min(4, max(0.5, retry))))
                continue
            }
            guard http.statusCode == 200 else { throw URLError(.resourceUnavailable) }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(type, from: data)
        }
        throw URLError(.resourceUnavailable)
    }
}

private struct HomeLapReplayRequest {
    let session: HomeSessionArchive.Session
    let serverURL: URL
    let eventTitle: String
    let results: HomeSessionArchive.Results
}

nonisolated private struct HomeLapWeatherBand: Sendable {
    enum Metric: String, CaseIterable, Sendable {
        case air, track, rain, wind
    }

    struct Sample: Sendable {
        let minute: Double
        let value: Double
    }

    struct Segment: Sendable {
        let start: Double
        let end: Double
        let value: Double
    }

    let metric: Metric
    let segments: [Segment]
    let range: ClosedRange<Double>

    func value(at minute: Double) -> Double? {
        guard let segment = segments.last(where: { $0.start <= minute }),
              minute < segment.end || (minute == segment.end && segment.end == segments.last?.end) else {
            return nil
        }
        return segment.value
    }
}

private extension HomeLapWeatherBand.Metric {
    var title: String {
        switch self {
        case .air: "Température de l’air"
        case .track: "Température de la piste"
        case .rain: "Pluie"
        case .wind: "Vitesse du vent"
        }
    }

    var shortTitle: String {
        switch self {
        case .air: "Air"
        case .track: "Piste"
        case .rain: "Pluie"
        case .wind: "Vent"
        }
    }

    var colour: Color {
        switch self {
        case .air: .mint
        case .track: .orange
        case .rain: .blue
        case .wind: .cyan
        }
    }

    func formatted(_ value: Double) -> String {
        switch self {
        case .air, .track: value.formatted(.number.precision(.fractionLength(1))) + " °C"
        case .rain: value > 0 ? "Oui" : "Non"
        case .wind: (value * 3.6).formatted(.number.precision(.fractionLength(1))) + " km/h"
        }
    }
}

private struct HomeLapTimesCard: View {
    typealias Archive = HomeSessionArchive

    let session: Archive.Session
    let serverURL: URL
    let standings: [HomeFIADecisions.ChampionshipDriver]
    let page: HomeCircuitDetailPage
    let axisSpace: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var zoomed: Bool
    @Binding var axisBounds: [HomeLapInspectorContent.Axis: CGRect]
    @Binding var entrance: HomeLapChartEntrance
    @Binding var inspector: HomeLapInspectorContent?
    @State private var presence: [Archive.TrackPresenceSample] = []
    @State private var presenceSession: Int?
    @State private var data: Archive.LapTimeChartData?
    @State private var dataSession: Int?
    @State private var outgoingAt: Date?
    @State private var axisChange: HomeLapTimesChart.AxisChange?
    @State private var performanceMotion: HomeLapPerformanceView.SessionMotion?
    @State private var mutedDrivers: Set<Int> = []
    @State private var weatherMetrics: Set<HomeLapWeatherBand.Metric> = []
    @State private var weather: [HomeLapWeatherBand] = []
    @State private var weatherSession: Int?
    @State private var chartDrivers: [Archive.Driver] = []
    @State private var compound: String?
    @State private var failed = false
    @State private var attempt = 0

    private struct Load: Equatable {
        let session: Int
        let attempt: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if page == .lapTimes {
                lapTimeChart
            } else if let data, dataSession == session.sessionKey || page == .performance {
                if page != .trackPositions, !data.raceControlAvailable {
                    Text("Drapeaux indisponibles pour cette session.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                switch page {
                case .performance:
                    HomeLapPerformanceView(series: data.series, pitWindowBoundaries: data.pitWindowBoundaries,
                                           sessionKey: dataSession, motion: performanceMotion, entrance: $entrance)
                        .overlay { if failed { retryButton } }
                case .tyreEvolution, .trackPositions, .lapTimes, .results, .decisions:
                    EmptyView()
                }
            } else if failed {
                retryButton
            } else {
                ProgressView("Chargement des chronos…").font(.footnote)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: Load(session: session.sessionKey, attempt: attempt)) {
            await loadSession()
        }
    }

    private func loadSession() async {
        failed = false
        let requested = session
        if dataSession == requested.sessionKey {
            if case .some(.folding) = performanceMotion { performanceMotion = nil }
            if outgoingAt != nil {
                let now = Date.now
                if let axisChange,
                   let scale = data.flatMap({ HomeLapTimesChart.DurationScale(series: $0.series, compound: compound) }) {
                    self.axisChange = HomeLapTimesChart.AxisChange(previous: axisChange.scale(at: now),
                                                                   next: scale, startedAt: now)
                }
                entrance.traces = now
            }
            outgoingAt = nil
            return
        }
        do {
            let result = try await Archive.lapTimes(for: requested, serverURL: serverURL) { drivers in
                if data == nil { chartDrivers = drivers }
            }
            try Task.checkCancellation()
            if let data, page == .lapTimes, !reduceMotion {
                let now = Date.now
                let nativeScale = HomeLapTimesChart.DurationScale(series: data.series, compound: compound)
                let previous = axisChange?.scale(at: now) ?? nativeScale
                let next = HomeLapTimesChart.DurationScale(series: result.series, compound: nil)
                if let previous, let next, previous != next || axisChange != nil {
                    axisChange = HomeLapTimesChart.AxisChange(previous: previous, next: next, startedAt: now)
                } else {
                    axisChange = nil
                }
                if outgoingAt == nil { outgoingAt = now }
                try await Task.sleep(for: .seconds(HomeLapTimesChart.eraseDuration))
                try Task.checkCancellation()
            }
            let animatesPerformance = page == .performance && data != nil && !reduceMotion
            if animatesPerformance {
                try await foldPerformance()
                try Task.checkCancellation()
                performanceMotion = .arriving(.now)
            } else {
                performanceMotion = nil
            }
            compound = nil
            data = result
            dataSession = requested.sessionKey
            axisChange = nil
            outgoingAt = nil
        } catch {
            if !Task.isCancelled {
                if case .some(.folding) = performanceMotion { performanceMotion = nil }
                failed = true
            }
        }
    }

    private func foldPerformance() async throws {
        let startedAt: Date
        if case .some(.folding(let existing, _)) = performanceMotion {
            startedAt = existing
        } else {
            let previousArrival: Date?
            if case .some(.arriving(let date)) = performanceMotion { previousArrival = date }
            else { previousArrival = nil }
            startedAt = .now
            performanceMotion = .folding(startedAt, previousArrival: previousArrival)
        }
        let remaining = startedAt.addingTimeInterval(HomeLapPerformanceView.foldDuration).timeIntervalSinceNow
        if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
    }

    private var retryButton: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Chronos indisponibles.").font(.footnote).foregroundStyle(.secondary)
            Button("Réessayer") {
                HomeHaptics.selection()
                attempt += 1
            }.font(.caption)
        }
    }

    private var lapTimeChart: some View {
        let roster = Dictionary(grouping: chartDrivers, by: \.driverNumber).values.compactMap { $0.first }
        let series = data?.series ?? roster.map { driver in
            Archive.LapTimeSeries(id: driver.driverNumber, driver: driver, points: [])
        }
        let compounds = Set(series.flatMap(\.points).compactMap(\.compound)).sorted()
        let hasPoints = series.contains { !$0.points.isEmpty }
        let visiblePoints = series.contains { driver in
            driver.points.contains { compound == nil || $0.compound == compound }
        }
        let observations = weatherSession == dataSession ? weather : []
        let estimatedDuration = session.dateEnd.flatMap(Archive.date).flatMap { end in
            Archive.date(session.dateStart).map { end.timeIntervalSince($0) / 60 }
        }
        return VStack(alignment: .leading, spacing: 4) {
            if let data, !data.raceControlAvailable {
                Text("Drapeaux indisponibles pour cette session.").font(.caption2).foregroundStyle(.secondary)
            }
            HomeLapTimesChart(series: series, standings: standings,
                              endMinute: max(1, data?.endMinute ?? estimatedDuration ?? 60),
                              compound: compound, zoomed: $zoomed, readySession: dataSession,
                              loading: dataSession != session.sessionKey && !failed, outgoingAt: outgoingAt,
                              axisChange: axisChange, weather: observations, weatherMetrics: weatherMetrics,
                              trackFlags: data?.trackFlags ?? [],
                              presence: presenceSession == dataSession ? presence : [],
                              axisSpace: axisSpace, axisBounds: $axisBounds,
                              mutedDrivers: $mutedDrivers, entrance: $entrance, inspector: $inspector)
                .overlay {
                    if failed { retryButton }
                    else if dataSession == session.sessionKey && !hasPoints {
                        Text("Aucun tour rapide chronométré et horodaté.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if dataSession == session.sessionKey && !visiblePoints && outgoingAt == nil {
                        Text("Aucun chrono avec ces filtres.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            HStack(spacing: 8) {
                if !compounds.isEmpty {
                    Menu {
                        Picker("Gomme", selection: $compound.homeHapticSelection) {
                            Text("Tous les pneus").tag(nil as String?)
                            ForEach(compounds, id: \.self) { tyre in
                                Text(Self.compoundName(tyre)).tag(Optional(tyre))
                            }
                        }
                    } label: {
                        Label(compound.map(Self.compoundName) ?? "Pneus", systemImage: "circle.circle")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .frame(height: 38)
                            .modifier(HomeGlass(radius: 19))
                    }
                    .tint(.white)
                    .disabled(outgoingAt != nil)
                } else if data != nil {
                    Text("Gommes indisponibles")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                weatherMenu
            }
            .modifier(HomeCircuitFooterClearance())
        }
        .task(id: dataSession) {
            await loadWeather()
        }
        .task(id: dataSession) {
            await loadTrackPresence()
        }
    }

    private var weatherMenu: some View {
        Menu {
            ForEach(HomeLapWeatherBand.Metric.allCases, id: \.self) { metric in
                Toggle(metric.title, isOn: Binding(
                    get: { weatherMetrics.contains(metric) },
                    set: { visible in
                        guard visible != weatherMetrics.contains(metric) else { return }
                        HomeHaptics.selection()
                        if visible { weatherMetrics.insert(metric) }
                        else { weatherMetrics.remove(metric) }
                    }
                ))
            }
            if !weatherMetrics.isEmpty {
                Button("Masquer les données météo") {
                    HomeHaptics.selection()
                    weatherMetrics.removeAll()
                }
                if let dataSession, dataSession != weatherSession {
                    Text("Chargement de la météo…")
                } else if let dataSession, dataSession == weatherSession {
                    let available = Set(weather.map(\.metric))
                    if !weatherMetrics.isSubset(of: available) {
                        Text("Certaines mesures sont indisponibles.")
                    }
                }
            }
        } label: {
            Label("Piste", systemImage: weatherMetrics.isEmpty ? "cloud.sun" : "cloud.sun.fill")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .frame(height: 38)
                .modifier(HomeGlass(radius: 19))
        }
        .tint(.white)
    }

    private func loadWeather() async {
        let requested = session
        guard dataSession == requested.sessionKey, weatherSession != requested.sessionKey, let data else { return }
        let bands = try? await Archive.lapChartWeather(for: requested, serverURL: serverURL,
                                                       start: data.sessionStart, endMinute: data.endMinute)
        guard !Task.isCancelled, dataSession == requested.sessionKey else { return }
        weather = bands ?? []
        weatherSession = requested.sessionKey
    }

    private func loadTrackPresence() async {
        let requested = session
        guard dataSession == requested.sessionKey, presenceSession != requested.sessionKey, let data else { return }
        let samples = try? await Archive.trackPresence(for: requested, serverURL: serverURL, start: data.sessionStart)
        guard !Task.isCancelled, dataSession == requested.sessionKey else { return }
        presence = samples ?? []
        presenceSession = requested.sessionKey
    }

    nonisolated fileprivate static func compoundName(_ compound: String) -> String {
        switch compound {
        case "SOFT": "Tendres"
        case "MEDIUM": "Mediums"
        case "HARD": "Durs"
        case "INTERMEDIATE": "Intermédiaires"
        case "WET": "Pluie"
        default: compound.capitalized
        }
    }
}

private struct HomeLapSelectionLine: View {
    let axis: HomeLapInspectorContent.Axis
    let length: CGFloat
    let closing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var extended = false

    var body: some View {
        let vertical = axis == .time
        let progress: CGFloat = !closing && (extended || reduceMotion) ? 1 : 0
        Rectangle()
            .fill(.white.opacity(0.68))
            .frame(width: vertical ? 1 : length, height: vertical ? length : 1)
            .scaleEffect(x: vertical ? 1 : progress, y: vertical ? progress : 1,
                         anchor: vertical ? .bottom : .trailing)
            .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { extended = true } }
            .animation(reduceMotion ? nil : .easeIn(duration: 0.25), value: closing)
    }
}

private struct HomeLapDurationBadge: View {
    let value: Double
    let width: CGFloat
    let closing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var opened = false

    var body: some View {
        let visible = !closing && (opened || reduceMotion)
        Text(HomeSessionArchive.formatted(value))
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white)
            .frame(width: width, height: 24)
            .modifier(HomeGlass(radius: 12))
            .scaleEffect(visible || reduceMotion ? 1 : 0.72, anchor: .leading)
            .opacity(visible ? 1 : 0)
            .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { opened = true } }
            .animation(reduceMotion ? nil : .easeIn(duration: 0.25), value: closing)
    }
}

private struct HomeLapTimesChart: View {
    typealias Series = HomeSessionArchive.LapTimeSeries

    let series: [Series]
    let standings: [HomeFIADecisions.ChampionshipDriver]
    let endMinute: Double
    let compound: String?
    @Binding var zoomed: Bool
    let readySession: Int?
    let loading: Bool
    let outgoingAt: Date?
    let axisChange: AxisChange?
    let weather: [HomeLapWeatherBand]
    let weatherMetrics: Set<HomeLapWeatherBand.Metric>
    let trackFlags: [HomeSessionArchive.TrackFlagSample]
    let presence: [HomeSessionArchive.TrackPresenceSample]
    let axisSpace: String
    @Binding var axisBounds: [HomeLapInspectorContent.Axis: CGRect]
    @Binding var mutedDrivers: Set<Int>
    @Binding var entrance: HomeLapChartEntrance
    @Binding var inspector: HomeLapInspectorContent?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animating = true

    static let eraseDuration: TimeInterval = 0.55
    private static let driverFadeDuration: TimeInterval = 0.28
    private var ready: Bool { readySession != nil }

    private let axisDuration: TimeInterval = 0.56
    private let gridDuration: TimeInterval = 0.30
    private let traceDuration: TimeInterval = 1.15
    private let legendStagger: TimeInterval = 0.036

    private struct Entrance: Equatable {
        let session: Int?
        let drivers: Int
        let outgoingAt: Date?
        let axisChangeAt: Date?
    }

    fileprivate struct DurationScale: Equatable {
        let fastest: Double
        let slowest: Double

        init(fastest: Double, slowest: Double) {
            self.fastest = fastest
            self.slowest = slowest
        }

        init?(series: [Series], compound: String?) {
            var lower = Double.infinity
            var upper = -Double.infinity
            for driver in series {
                for lap in driver.points where compound == nil || lap.compound == compound {
                    lower = min(lower, lap.duration)
                    upper = max(upper, lap.duration)
                }
            }
            guard lower.isFinite, upper.isFinite else { return nil }
            fastest = lower
            slowest = upper
        }
    }

    fileprivate struct AxisChange {
        let previous: DurationScale
        let next: DurationScale
        let startedAt: Date

        func progress(at now: Date) -> Double {
            let t = min(1, max(0, now.timeIntervalSince(startedAt) / HomeLapTimesChart.eraseDuration))
            return t * t * (3 - 2 * t)
        }

        func scale(at now: Date) -> DurationScale {
            let fraction = progress(at: now)
            return DurationScale(fastest: previous.fastest + (next.fastest - previous.fastest) * fraction,
                                 slowest: previous.slowest + (next.slowest - previous.slowest) * fraction)
        }
    }

    private struct RevealPoint {
        let driver: Int
        let index: Int
        let score: Double
        let axisGate: Double
    }

    private static let leftGutter: CGFloat = 44
    private static let rightGutter: CGFloat = 53
    fileprivate static let pageSwipeEdge: CGFloat = 16
    private static let topInset: CGFloat = 20
    private static let plotInsets: CGFloat = 54
    private static let temperatureHeight: CGFloat = 65
    private static let windHeight: CGFloat = 18
    private static let timeAxisHeight: CGFloat = 38

    private var temperatures: [HomeLapWeatherBand] {
        weather.filter { ($0.metric == .air || $0.metric == .track) && weatherMetrics.contains($0.metric) }
    }

    private var wind: HomeLapWeatherBand? {
        weatherMetrics.contains(.wind) ? weather.first { $0.metric == .wind } : nil
    }

    private var showsTemperatures: Bool {
        weatherMetrics.contains(.air) || weatherMetrics.contains(.track)
    }

    private var weatherHeight: CGFloat {
        (showsTemperatures ? Self.temperatureHeight : 0) + (weatherMetrics.contains(.wind) ? Self.windHeight : 0)
    }

    private struct DriverFade: Equatable {
        let from: Double
        let startedAt: Date
    }

    @State private var driverFades: [Int: DriverFade] = [:]
    private typealias Axis = HomeLapInspectorContent.Axis

    private struct Inspection {
        let axis: Axis
        let value: Double
        let fingerOffset: CGFloat
        let startedAt: Date
    }

    @State private var selection: Inspection?
    @State private var inspectionExpiry: Date?
    @State private var inspectionClosing = false
    @GestureState private var touchingAxis: Axis? = nil

    private struct ViewportGesture {
        var translation: CGFloat = 0
        var magnification: CGFloat = 1
        var anchor: CGFloat = 0.5
    }

    fileprivate struct PanMotion {
        let startedAt: Date
        let start: Double
        let end: Double
        let duration: TimeInterval
        var elasticLength: Double? = nil

        private static let stiffness = 0.42
        private static let stretchLimit = 0.28

        static func resisted(_ excess: Double, length: Double) -> Double {
            let limit = length * stretchLimit
            return stiffness * excess / (1 + abs(excess) / limit)
        }

        func position(at now: Date) -> Double {
            let elapsed = max(0, now.timeIntervalSince(startedAt))
            guard elapsed > 0 else { return start }
            guard elapsed < duration else { return end }
            let remaining = 1 - elapsed / duration
            let weight = remaining * remaining * remaining
            guard let elasticLength else { return end + (start - end) * weight }

            // Ease out the visible stretch, then convert back to the raw gesture position.
            let stretch = Self.resisted(start - end, length: elasticLength) * weight
            let limit = elasticLength * Self.stretchLimit
            return end + stretch / (Self.stiffness - abs(stretch) / limit)
        }
    }

    @State private var panMotion: PanMotion?
    @State private var panStart = 0.0
    @State private var zoomFactor = 1.0
    @GestureState private var viewportGesture = ViewportGesture()

    fileprivate struct TeamStyle {
        let colour: Color
        let dashed: Bool
    }

    fileprivate static func teamColour(_ value: String?) -> Color? {
        let hex = value?.trimmingCharacters(in: CharacterSet(charactersIn: "#")) ?? ""
        guard hex.count == 6, let rgb = UInt32(hex, radix: 16) else { return nil }
        return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }

    var body: some View {
        observedChart
            .accessibilityLabel("Temps au tour par pilote")
            .accessibilityHint("Pincez le graphique pour zoomer. Glissez sur un axe pour inspecter les données.")
            .accessibilityAdjustableAction { direction in
                adjustAccessiblePan(direction)
            }
    }

    private var observedChart: some View {
        scheduledChart
            .onChange(of: touchingAxis) { (_: Axis?, activeAxis: Axis?) in
                if activeAxis == nil { scheduleInspectionExpiry() }
            }
            .onChange(of: outgoingAt) { clearInspection() }
            .onChange(of: readySession) { clearInspection() }
            .onChange(of: endMinute) { updatePanBounds() }
    }

    private var scheduledChart: some View {
        let entranceID = Entrance(session: readySession, drivers: series.count, outgoingAt: outgoingAt,
                                  axisChangeAt: axisChange?.startedAt)
        let panID: Date? = panMotion?.startedAt
        return chartViewport
            .task(id: entranceID) { await scheduleEntrance() }
            .task(id: driverFades) { await finishDriverFades() }
            .task(id: panID) { await finishPan() }
            .task(id: inspectionExpiry) { await expireInspection() }
    }

    private var chartViewport: some View {
        let paused = panMotion == nil
        let schedule: AnimationTimelineSchedule = .animation(minimumInterval: 1.0 / 60.0, paused: paused)
        return GeometryReader { viewport in
            SwiftUI.TimelineView(schedule) { timeline in
                let date: Date = paused ? Date.now : timeline.date
                chart(in: viewport.size, at: date)
            }
        }
    }

    private func updatePanBounds() {
        panMotion = nil
        let lastStart = endMinute - endMinute / zoomFactor
        panStart = min(max(0, panStart), lastStart)
    }

    private func adjustAccessiblePan(_ direction: AccessibilityAdjustmentDirection) {
        guard zoomed else { return }
        let window = endMinute / zoomFactor
        stopPan(at: Date.now)
        switch direction {
        case .increment: panStart = min(endMinute - window, panStart + window / 3)
        case .decrement: panStart = max(0, panStart - window / 3)
        @unknown default: break
        }
    }

    private func chart(in size: CGSize, at now: Date) -> some View {
        let window = timeWindow(for: viewportGesture, width: size.width, at: now)
        let rect = plotRect(in: size)
        let timeAxis = CGRect(x: rect.minX, y: rect.maxY - 4,
                              width: rect.width, height: Self.timeAxisHeight)
        let durationAxis = CGRect(x: rect.maxX, y: rect.minY,
                                  width: Self.rightGutter - Self.pageSwipeEdge, height: rect.height)
        let scale = DurationScale(series: series, compound: compound)
        let hasAxes = ready && outgoingAt == nil && rect.width > 0 && rect.height > 0
        let hasDurationAxis = hasAxes && scale != nil
        let excludedAxes = hasDurationAxis ? [timeAxis, durationAxis] : (hasAxes ? [timeAxis] : [])
        let content = hasAxes ? inspectionContent(in: window) : nil
        return plot(from: window.lowerBound, to: window.upperBound, height: size.height)
            .clipped()
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    if hasAxes {
                        axisInteraction(.time, in: timeAxis, plot: rect, window: window, scale: scale)
                    }
                    if hasDurationAxis {
                        axisInteraction(.duration, in: durationAxis, plot: rect, window: window, scale: scale)
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if hasAxes, let selection {
                    ZStack {
                        selectionOverlay(selection, plot: rect, window: window, scale: scale)
                    }
                    .allowsHitTesting(false)
                }
            }
            .simultaneousGesture(zoomGesture(width: size.width, excluding: excludedAxes),
                                 including: ready ? .all : .none)
            .onChange(of: content, initial: true) { inspector = content }
            .onChange(of: hasAxes) {
                if !hasAxes { axisBounds.removeAll() }
            }
            .onChange(of: hasDurationAxis) {
                if !hasDurationAxis { axisBounds.removeValue(forKey: .duration) }
            }
    }

    private func timeWindow(for gesture: ViewportGesture, width: CGFloat, at now: Date) -> ClosedRange<Double> {
        let origin = panMotion?.position(at: now) ?? panStart
        let length = endMinute / boundedZoom(gesture.magnification)
        let raw = rawStart(for: gesture, width: width, origin: origin)
        let edge = min(endMinute - length, max(0, raw))
        let excess = raw - edge
        let first = edge + (reduceMotion ? 0 : PanMotion.resisted(excess, length: length))
        return first...(first + length)
    }

    private func rawStart(for gesture: ViewportGesture, width: CGFloat, origin: Double) -> Double {
        let plotWidth = max(1, width - Self.leftGutter - Self.rightGutter)
        let oldLength = endMinute / zoomFactor
        let length = endMinute / boundedZoom(gesture.magnification)
        let anchor = unit(Double((gesture.anchor * width - Self.leftGutter) / plotWidth))
        let shift = Double(gesture.translation / plotWidth) * length
        return origin + anchor * (oldLength - length) - shift
    }

    private func boundedZoom(_ magnification: CGFloat) -> Double {
        min(12, max(1, zoomFactor * Double(magnification)))
    }

    private func zoomGesture(width: CGFloat, excluding axes: [CGRect]) -> some Gesture {
        DragGesture(minimumDistance: 8).simultaneously(with: MagnifyGesture())
            .updating($viewportGesture) { value, state, _ in
                let drag = value.second == nil ? chartDrag(value.first, width: width, excluding: axes) : nil
                state.translation = drag?.translation.width ?? 0
                state.magnification = value.second?.magnification ?? 1
                state.anchor = value.second?.startAnchor.x ?? 0.5
            }
            .onChanged { value in
                guard chartDrag(value.first, width: width, excluding: axes) != nil || value.second != nil else { return }
                stopPan(at: .now, clamped: false)
            }
            .onEnded { value in
                let drag = value.second == nil ? chartDrag(value.first, width: width, excluding: axes) : nil
                guard drag != nil || value.second != nil else { return }
                let gesture = ViewportGesture(translation: drag?.translation.width ?? 0,
                                              magnification: value.second?.magnification ?? 1,
                                              anchor: value.second?.startAnchor.x ?? 0.5)
                finishViewportGesture(gesture, width: width, predictedWidth: drag?.predictedEndTranslation.width)
            }
    }

    private func finishViewportGesture(_ gesture: ViewportGesture, width: CGFloat, predictedWidth: CGFloat?) {
        let start = rawStart(for: gesture, width: width, origin: panStart)
        let factor = boundedZoom(gesture.magnification)
        zoomFactor = factor > 1.015 ? factor : 1
        zoomed = zoomFactor > 1
        guard let predictedWidth, zoomed else {
            panMotion = nil
            panStart = min(endMinute - endMinute / zoomFactor, max(0, start))
            return
        }
        let plotWidth = max(1, width - Self.leftGutter - Self.rightGutter)
        let projected = Double((predictedWidth - gesture.translation) / plotWidth)
        releasePan(from: start, projected: projected)
    }

    private func chartDrag(_ drag: DragGesture.Value?, width: CGFloat, excluding axes: [CGRect]) -> DragGesture.Value? {
        guard zoomed, let drag, drag.startLocation.x < width - Self.pageSwipeEdge,
              !axes.contains(where: { $0.contains(drag.startLocation) }) else { return nil }
        return drag
    }

    private func releasePan(from start: Double, projected: Double) {
        let length = endMinute / zoomFactor
        let limit = endMinute - length
        let projectedStart = start - min(1.75, max(-1.75, projected)) * length
        let end = min(limit, max(0, projectedStart))
        if reduceMotion {
            panStart = min(limit, max(0, start))
            panMotion = nil
            return
        }
        let now = Date.now
        let startEdge = min(limit, max(0, start))
        if start != startEdge {
            panMotion = PanMotion(startedAt: now, start: start, end: startEdge, duration: 0.30,
                                  elasticLength: length)
        } else if abs(end - start) >= length * 0.004 {
            let distance = abs(end - start)
            let projectedDistance = abs(projectedStart - start)
            let duration = max(0.10, 0.45 * distance / projectedDistance)
            panMotion = PanMotion(startedAt: now, start: start, end: end, duration: duration)
        } else {
            panStart = end
            panMotion = nil
            return
        }
        panStart = start
    }

    private func stopPan(at now: Date, clamped: Bool = true) {
        guard let panMotion else { return }
        let position = panMotion.position(at: now)
        panStart = clamped ? min(endMinute - endMinute / zoomFactor, max(0, position)) : position
        self.panMotion = nil
    }

    private func finishPan() async {
        guard let motion = panMotion else { return }
        let remaining = motion.startedAt.addingTimeInterval(motion.duration).timeIntervalSinceNow
        do {
            if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
        } catch { return }
        guard !Task.isCancelled, panMotion?.startedAt == motion.startedAt else { return }
        panStart = motion.end
        panMotion = nil
    }

    private func plotRect(in size: CGSize) -> CGRect {
        CGRect(x: Self.leftGutter, y: Self.topInset,
               width: size.width - Self.leftGutter - Self.rightGutter,
               height: size.height - Self.plotInsets - weatherHeight)
    }

    private func axisInteraction(_ axis: Axis, in hitBox: CGRect, plot: CGRect,
                                 window: ClosedRange<Double>, scale: DurationScale?) -> some View {
        Color.clear
            .frame(width: hitBox.width, height: hitBox.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($touchingAxis) { _, active, _ in active = axis }
                .onChanged { drag in
                    let value: Double
                    if axis == .time {
                        let fraction = unit(Double(drag.location.x / plot.width))
                        value = min(endMinute, max(0, window.lowerBound + fraction * (window.upperBound - window.lowerBound)))
                    } else if let scale {
                        let fraction = unit(Double(drag.location.y / plot.height))
                        value = scale.slowest - fraction * (scale.slowest - scale.fastest)
                    } else { return }
                    let fingerOffset = axis == .time ? min(hitBox.height - 4, max(0, drag.location.y - 4)) : 0
                    select(axis, value: value, fingerOffset: fingerOffset)
                }
                .onEnded { _ in scheduleInspectionExpiry() })
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(axisSpace))
            } action: { bounds in
                axisBounds[axis] = bounds
            }
            .padding(.leading, hitBox.minX)
            .padding(.top, hitBox.minY)
            .accessibilityHidden(true)
    }

    private func select(_ axis: Axis, value: Double, fingerOffset: CGFloat) {
        let now = Date.now
        let begins = selection?.axis != axis || inspectionExpiry != nil
        if begins {
            HomeHaptics.selection()
            stopPan(at: now)
        }
        inspectionExpiry = nil
        inspectionClosing = false
        let startedAt = begins ? now : selection?.startedAt ?? now
        selection = Inspection(axis: axis, value: value, fingerOffset: fingerOffset, startedAt: startedAt)
    }

    private func scheduleInspectionExpiry() {
        if selection != nil, inspectionExpiry == nil {
            inspectionExpiry = .now.addingTimeInterval(2.5)
        }
    }

    private func expireInspection() async {
        guard let expiry = inspectionExpiry else { return }
        do {
            try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
        } catch { return }
        guard !Task.isCancelled, inspectionExpiry == expiry else { return }
        inspectionClosing = true
        do { try await Task.sleep(for: .milliseconds(460)) }
        catch { return }
        guard !Task.isCancelled, inspectionExpiry == expiry else { return }
        clearInspection()
    }

    private func clearInspection() {
        inspectionExpiry = nil
        inspectionClosing = false
        selection = nil
        inspector = nil
    }

    @ViewBuilder
    private func selectionOverlay(_ selection: Inspection, plot: CGRect, window: ClosedRange<Double>,
                                  scale: DurationScale?) -> some View {
        if selection.axis == .time, window.contains(selection.value) {
            let fraction = (selection.value - window.lowerBound) / (window.upperBound - window.lowerBound)
            let x = plot.minX + plot.width * CGFloat(fraction)
            let length = plot.height + selection.fingerOffset
            HomeLapSelectionLine(axis: .time, length: length, closing: inspectionClosing)
                .id(selection.startedAt)
                .position(x: x, y: plot.minY + length / 2)
        } else if selection.axis == .duration, let scale {
            let span = scale.slowest - scale.fastest
            let fraction = span > 0 ? unit((scale.slowest - selection.value) / span) : 0.5
            let y = plot.minY + plot.height * CGFloat(fraction)
            HomeLapSelectionLine(axis: .duration, length: plot.width, closing: inspectionClosing)
                .id(selection.startedAt)
                .position(x: plot.midX, y: y)
            HomeLapDurationBadge(value: selection.value, width: Self.rightGutter - 2, closing: inspectionClosing)
                .id(selection.startedAt)
                .position(x: plot.maxX + Self.rightGutter / 2, y: y)
        }
    }

    private func inspectionContent(in window: ClosedRange<Double>) -> HomeLapInspectorContent? {
        guard let selection else { return nil }
        let value = selection.value
        if selection.axis == .duration {
            let drivers = series.compactMap { driver -> HomeLapInspectorContent.Driver? in
                let nearest = driver.points.lazy.filter {
                    window.contains($0.minute) && (compound == nil || $0.compound == compound)
                        && abs($0.duration - value) <= 0.25
                }.min { abs($0.duration - value) < abs($1.duration - value) }
                guard let nearest else { return nil }
                return .init(id: driver.id, code: driver.code, duration: nearest.duration,
                             colour: driver.driver?.teamColour)
            }.sorted {
                let left = abs($0.duration - value)
                let right = abs($1.duration - value)
                return left == right ? $0.code < $1.code : left < right
            }
            return .init(axis: .duration, title: HomeSessionArchive.formatted(value), drivers: drivers,
                         closing: inspectionClosing)
        }
        let flag = trackFlags.last { $0.minute <= value }?.flag
        var readings = HomeLapWeatherBand.Metric.allCases.map { metric in
            let reading = weather.first { $0.metric == metric }?.value(at: value)
            return HomeLapInspectorContent.Reading(id: metric.shortTitle,
                                                    value: reading.map { metric.formatted($0) } ?? "—")
        }
        let count = presence.last { $0.minute <= value }?.count
        readings.append(.init(id: "Pilotes en piste", value: count.map { String($0) } ?? "—"))
        let stamp = String(HomeSessionArchive.formatted(value * 60).dropLast(4))
        return .init(axis: .time, title: stamp, flag: flag, flagTitle: flagTitle(flag), readings: readings,
                     closing: inspectionClosing)
    }

    private func flagTitle(_ flag: CircuitRaceFlag?) -> String {
        switch flag {
        case .some(.yellow): "Drapeau jaune"
        case .some(.doubleYellow): "Double drapeau jaune"
        case .some(.red): "Drapeau rouge"
        case .some(.safetyCar): "Voiture de sécurité"
        case .some(.virtualSafetyCar): "Voiture de sécurité virtuelle"
        case .some(.green): "Drapeau vert"
        case .some(.chequered): "Drapeau à damier"
        case nil: "Drapeau non renseigné"
        }
    }

    private var sceneEnd: Date {
        let axesEnd = entrance.axes?.addingTimeInterval(axisDuration + gridDuration) ?? .distantFuture
        guard let legendStart = entrance.legend, !series.isEmpty else { return axesEnd }
        let legendEnd = legendStart.addingTimeInterval(Double(series.count - 1) * legendStagger + 0.38)
        return max(axesEnd, legendEnd)
    }

    private func scheduleEntrance() async {
        let now = Date.now
        if entrance.axes == nil { entrance.axes = now }
        if entrance.legend == nil, !series.isEmpty {
            let axes = entrance.axes ?? now
            entrance.legend = max(now, axes.addingTimeInterval(0.23))
        }
        if let readySession, entrance.sessionKey != readySession, outgoingAt == nil {
            entrance.sessionKey = readySession
            entrance.traces = now
        }
        let traceEnd = entrance.traces?.addingTimeInterval(traceDuration) ?? .distantPast
        let eraseEnd = outgoingAt?.addingTimeInterval(Self.eraseDuration) ?? .distantPast
        let axisEnd = axisChange?.startedAt.addingTimeInterval(Self.eraseDuration) ?? .distantPast
        let end = max(sceneEnd, traceEnd, eraseEnd, axisEnd)
        animating = !reduceMotion && end > now
        guard animating else { return }
        do { try await Task.sleep(for: .seconds(end.timeIntervalSince(now))) }
        catch { return }
        animating = false
    }

    private func plot(from start: Double, to end: Double, height: CGFloat) -> some View {
        let visible = series.map { driver in
            var filtered = driver
            filtered.points = driver.points.filter { compound == nil || $0.compound == compound }
            return filtered
        }
        let scale = DurationScale(series: series, compound: compound)
        let bottom = scale?.fastest ?? 0
        let top = scale?.slowest ?? 0
        let windowPoints = visible.flatMap(\.points).filter { start <= $0.minute && $0.minute <= end }
        let minuteStep = max(zoomed ? 0.25 : 1, tickInterval(end - start))
        let ordered = visible.sorted { $0.code == $1.code ? $0.id < $1.id : $0.code < $1.code }
        let labelHeight = max(0, height - Self.plotInsets - weatherHeight)
        let labelSpacing = labelHeight / CGFloat(max(1, ordered.count))

        let styles = Self.teamStyles(for: series, standings: standings)
        let revealOrder = ordered.flatMap { driver in
            driver.points.enumerated().map { index, lap in
                let horizontal = (lap.minute - start) / max(1e-6, end - start)
                let vertical = top == bottom ? 0.5 : (lap.duration - bottom) / (top - bottom)
                return RevealPoint(driver: driver.id, index: index, score: horizontal + vertical,
                                   axisGate: unit(max(horizontal, vertical)))
            }
        }.sorted {
            if $0.score != $1.score { return $0.score < $1.score }
            return ($0.driver, $0.index) < ($1.driver, $1.index)
        }
        var ranks = Dictionary(uniqueKeysWithValues: ordered.map {
            ($0.id, Array(repeating: 0, count: $0.points.count))
        })
        var gates: [Double] = []
        for (rank, point) in revealOrder.enumerated() {
            ranks[point.driver]?[point.index] = rank
            gates.append(max(gates.last ?? 0, point.axisGate))
        }

        let currentTicks = ready ? (axisChange?.next ?? scale).map { durationTicks(for: $0) } ?? [] : []
        let previousTicks = axisChange.map { durationTicks(for: $0.previous) } ?? []
        let data = PlotData(start: start, end: end, fastest: bottom, slowest: top,
                            minuteTicks: axisTicks(from: max(0, start), to: min(endMinute, end), step: minuteStep),
                            durationTicks: currentTicks, previousDurationTicks: previousTicks,
                            drivers: ordered, styles: styles,
                            ranks: ranks, gates: gates, labelSpacing: labelSpacing)
        return animatedPlot(data)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                driverButtons(ordered, rowHeight: labelSpacing)
            }
            .accessibilityValue("\(ordered.count) pilotes, \(windowPoints.count) tours")
    }

    private func driverButtons(_ drivers: [Series], rowHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(drivers) { driver in
                let muted = mutedDrivers.contains(driver.id)
                Button {
                    toggleDriver(driver.id)
                } label: {
                    Color.clear
                        .frame(width: Self.leftGutter, height: rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(driver.driver?.fullName ?? driver.code)
                .accessibilityValue(muted ? "Chronos atténués" : "Chronos au premier plan")
            }
        }
        .padding(.top, Self.topInset)
    }

    private func toggleDriver(_ id: Int) {
        HomeHaptics.selection()
        let now = Date.now
        if !reduceMotion {
            driverFades[id] = DriverFade(from: driverOpacity(id, at: now), startedAt: now)
        }
        if mutedDrivers.contains(id) { mutedDrivers.remove(id) }
        else { mutedDrivers.insert(id) }
    }

    private func driverOpacity(_ id: Int, at now: Date) -> Double {
        let target: Double = mutedDrivers.contains(id) ? 0.25 : 1
        guard !reduceMotion, let fade = driverFades[id] else { return target }
        let t = unit(now.timeIntervalSince(fade.startedAt) / Self.driverFadeDuration)
        return fade.from + (target - fade.from) * t * t * (3 - 2 * t)
    }

    private func finishDriverFades() async {
        guard let start = driverFades.values.map(\.startedAt).max() else { return }
        let remaining = start.addingTimeInterval(Self.driverFadeDuration).timeIntervalSinceNow
        if remaining > 0 {
            do { try await Task.sleep(for: .seconds(remaining)) }
            catch { return }
        }
        if !Task.isCancelled { driverFades.removeAll() }
    }

    private struct PlotData {
        let start: Double
        let end: Double
        let fastest: Double
        let slowest: Double
        let minuteTicks: [Double]
        let durationTicks: [Double]
        let previousDurationTicks: [Double]
        let drivers: [Series]
        let styles: [Int: TeamStyle]
        let ranks: [Int: [Int]]
        let gates: [Double]
        let labelSpacing: CGFloat
    }

    private struct PlotGeometry {
        let rect: CGRect
        let start: Double
        let end: Double
        let fastest: Double
        let slowest: Double

        func x(_ minute: Double) -> CGFloat {
            let fraction = (minute - start) / (end - start)
            return rect.minX + rect.width * CGFloat(fraction)
        }

        func y(_ duration: Double) -> CGFloat {
            guard slowest > fastest else { return rect.midY }
            let fraction = (duration - fastest) / (slowest - fastest)
            return rect.maxY - rect.height * CGFloat(fraction)
        }

        func point(for lap: Series.Point) -> CGPoint {
            CGPoint(x: x(lap.minute), y: y(lap.duration))
        }
    }

    private struct DrawingFrame {
        let now: Date
        let elapsed: TimeInterval
        let legendElapsed: TimeInterval
        let axisProgress: Double
        let scaleProgress: Double
        let fadeSpan: Double
        let revealPosition: Double
    }

    private func animatedPlot(_ data: PlotData) -> some View {
        let paused = (!animating && driverFades.isEmpty) || reduceMotion
        let schedule: AnimationTimelineSchedule = .animation(minimumInterval: 1.0 / 60, paused: paused)
        return SwiftUI.TimelineView(schedule) { timeline in
            drawingView(data, at: paused ? Date.now : timeline.date)
        }
    }

    private func drawingView(_ data: PlotData, at now: Date) -> some View {
        let frame = drawingFrame(at: now, pointCount: data.gates.count)
        let erased = outgoingAt.map { now.timeIntervalSince($0) >= Self.eraseDuration } ?? !ready
        let showLoading = loading && erased && (reduceMotion || now >= sceneEnd)
        return Canvas { context, size in
            drawPlot(context, size: size, data: data, frame: frame)
        }
        .overlay {
            if showLoading {
                ProgressView()
                    .accessibilityLabel("Chargement des chronos")
            }
        }
    }

    private func drawingFrame(at now: Date, pointCount: Int) -> DrawingFrame {
        let elapsed = entrance.axes.map { now.timeIntervalSince($0) } ?? 0
        let legendElapsed = entrance.legend.map { now.timeIntervalSince($0) } ?? -Double.infinity
        let axisProgress: Double = reduceMotion ? 1 : unit(elapsed / axisDuration)
        let scaleProgress = reduceMotion ? 1 : axisChange?.progress(at: now) ?? 1
        let progress: Double
        if let outgoingAt {
            let beforeErase = entrance.traces.map { outgoingAt.timeIntervalSince($0) } ?? traceDuration
            let eraseProgress = unit(now.timeIntervalSince(outgoingAt) / Self.eraseDuration)
            progress = unit(beforeErase / traceDuration) * (1 - eraseProgress)
        } else if reduceMotion {
            progress = 1
        } else if let readySession, entrance.sessionKey == readySession, let traceStart = entrance.traces {
            progress = unit(now.timeIntervalSince(traceStart) / traceDuration)
        } else {
            progress = 0
        }
        let count = Double(pointCount)
        let fadeSpan = max(1, count * 0.13)
        let revealPosition = progress * (count + fadeSpan + 1)
        return DrawingFrame(now: now, elapsed: elapsed, legendElapsed: legendElapsed, axisProgress: axisProgress,
                            scaleProgress: scaleProgress, fadeSpan: fadeSpan, revealPosition: revealPosition)
    }

    private func drawPlot(_ context: GraphicsContext, size: CGSize, data: PlotData, frame: DrawingFrame) {
        let rect = plotRect(in: size)
        guard rect.width > 0, rect.height > 0, data.end > data.start else { return }
        let scale = reduceMotion ? axisChange?.next : axisChange?.scale(at: frame.now)
        let geometry = PlotGeometry(rect: rect, start: data.start, end: data.end,
                                    fastest: scale?.fastest ?? data.fastest, slowest: scale?.slowest ?? data.slowest)
        drawRain(in: context, geometry: geometry)
        drawAxes(in: context, size: size, geometry: geometry, data: data, frame: frame)
        drawWeather(in: context, geometry: geometry)
        for (index, driver) in data.drivers.enumerated() {
            guard let style = data.styles[driver.id] else { continue }
            let colour = style.colour.opacity(driverOpacity(driver.id, at: frame.now))
            let dash: [CGFloat] = style.dashed ? [3, 3] : []
            let labelY = rect.minY + (CGFloat(index) + 0.5) * data.labelSpacing
            let age = frame.legendElapsed - Double(index) * legendStagger
            drawDriverLabel(driver.code, in: context, x: rect.minX, y: labelY,
                            fontSize: min(11, data.labelSpacing), colour: colour, dash: dash, age: age)
        }

        guard frame.revealPosition > 0 else { return }
        var traces = context
        traces.clip(to: Path(rect.insetBy(dx: -1.6, dy: -1.6)))
        for muted in [true, false] {
            for driver in data.drivers where mutedDrivers.contains(driver.id) == muted {
                guard let style = data.styles[driver.id], let ranks = data.ranks[driver.id],
                      !driver.points.isEmpty else { continue }
                let dash: [CGFloat] = style.dashed ? [3, 3] : []
                let opacity = driverOpacity(driver.id, at: frame.now)
                if opacity < 1 {
                    var background = traces
                    background.opacity = opacity
                    background.drawLayer { layer in
                        drawTrace(driver.points, in: layer, geometry: geometry, ranks: ranks,
                                  gates: data.gates, colour: style.colour, dash: dash, frame: frame)
                    }
                } else {
                    drawTrace(driver.points, in: traces, geometry: geometry, ranks: ranks,
                              gates: data.gates, colour: style.colour, dash: dash, frame: frame)
                }
            }
        }
    }

    private func drawRain(in context: GraphicsContext, geometry: PlotGeometry) {
        guard weatherMetrics.contains(.rain), let rain = weather.first(where: { $0.metric == .rain }) else { return }
        let colour = Color(red: 0.08, green: 0.21, blue: 0.39)
        for segment in rain.segments where segment.value > 0 {
            let start = max(geometry.start, segment.start)
            let end = min(geometry.end, segment.end)
            guard end > start else { continue }
            let x = geometry.x(start)
            let rect = CGRect(x: x, y: geometry.rect.minY,
                              width: geometry.x(end) - x, height: geometry.rect.height)
            context.fill(Path(rect), with: .color(colour))
        }
    }

    private func drawWeather(in context: GraphicsContext, geometry: PlotGeometry) {
        let top = geometry.rect.maxY + 36
        if showsTemperatures {
            drawTemperatures(in: context, geometry: geometry, top: top)
        }
        if let wind {
            let y = top + (showsTemperatures ? Self.temperatureHeight : 0) + 5
            drawWind(wind, in: context, geometry: geometry, y: y)
        }
    }

    private func drawTemperatures(in context: GraphicsContext, geometry: PlotGeometry, top: CGFloat) {
        let bands = temperatures
        guard let lowest = bands.map({ $0.range.lowerBound }).min(),
              let highest = bands.map({ $0.range.upperBound }).max() else {
            drawLabel("Températures indisponibles", in: context,
                      at: CGPoint(x: geometry.rect.midX, y: top + 26))
            return
        }
        let lower = floor(lowest / 2) * 2
        let upper = max(lower + 4, ceil(highest / 2) * 2)
        let left = geometry.rect.minX
        let right = geometry.rect.maxX
        let bottom = top + 50
        func y(_ value: Double) -> CGFloat {
            bottom - (bottom - top) * CGFloat((value - lower) / (upper - lower))
        }

        for tick in [lower, (lower + upper) / 2, upper] {
            let level = y(tick)
            drawLine(in: context, from: CGPoint(x: left, y: level),
                     to: CGPoint(x: right, y: level), fraction: 1)
            drawLabel("\(Int(tick)) °C", in: context, at: CGPoint(x: right + 6, y: level),
                      anchor: .leading, fontSize: 8)
        }

        for (index, band) in bands.enumerated() {
            let metric = band.metric
            drawLabel(metric.shortTitle, in: context, at: CGPoint(x: 0, y: top + 13 + CGFloat(index) * 19),
                      anchor: .leading, colour: metric.colour)
            var path = Path()
            var previousEnd: Double?
            for segment in band.segments {
                let start = max(geometry.start, segment.start)
                let end = min(geometry.end, segment.end)
                guard end > start else { continue }
                let level = y(segment.value)
                let point = CGPoint(x: geometry.x(start), y: level)
                if previousEnd == start { path.addLine(to: point) }
                else { path.move(to: point) }
                path.addLine(to: CGPoint(x: geometry.x(end), y: level))
                previousEnd = end
            }
            context.stroke(path, with: .color(metric.colour),
                           style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
        }
    }

    private func drawWind(_ band: HomeLapWeatherBand, in context: GraphicsContext, geometry: PlotGeometry, y: CGFloat) {
        let plot = geometry.rect
        let metric = band.metric
        let backing = CGRect(x: plot.minX, y: y - 4, width: plot.width, height: 8)
        context.fill(Path(backing), with: .color(.white.opacity(0.08)))
        drawLabel(metric.shortTitle, in: context, at: CGPoint(x: 0, y: y),
                  anchor: .leading, colour: metric.colour)
        let span = band.range.upperBound - band.range.lowerBound
        for segment in band.segments {
            let start = max(geometry.start, segment.start)
            let end = min(geometry.end, segment.end)
            guard end > start else { continue }
            let level = span > 0 ? unit((segment.value - band.range.lowerBound) / span) : 0.5
            let height = 2 + 6 * CGFloat(level)
            let x = geometry.x(start)
            let rect = CGRect(x: x, y: y + 4 - height, width: geometry.x(end) - x, height: height)
            context.fill(Path(rect), with: .color(metric.colour.opacity(0.76)))
        }
        if let value = band.value(at: geometry.end) {
            drawLabel(metric.formatted(value), in: context, at: CGPoint(x: plot.maxX + 6, y: y),
                      anchor: .leading, colour: metric.colour, fontSize: 8)
        }
    }

    private func drawLabel(_ value: String, in context: GraphicsContext, at point: CGPoint,
                           anchor: UnitPoint = .center, colour: Color = .secondary,
                           fontSize: CGFloat = 9, opacity: Double = 1, scale: CGFloat = 1) {
        let font = Font.system(size: fontSize, weight: .medium, design: .monospaced)
        let text = Text(verbatim: value).font(font).foregroundColor(colour)
        var layer = context
        layer.opacity = opacity
        layer.translateBy(x: point.x, y: point.y)
        layer.scaleBy(x: scale, y: scale)
        layer.draw(layer.resolve(text), at: .zero, anchor: anchor)
    }

    private func drawLine(in context: GraphicsContext, from: CGPoint, to: CGPoint, fraction: Double,
                          colour: Color = .white.opacity(0.14), opacity: Double = 1) {
        let amount = CGFloat(fraction)
        let x = from.x + (to.x - from.x) * amount
        let y = from.y + (to.y - from.y) * amount
        var path = Path()
        path.move(to: from)
        path.addLine(to: CGPoint(x: x, y: y))
        context.stroke(path, with: .color(colour.opacity(opacity)), lineWidth: 1)
    }

    private func drawAxes(in context: GraphicsContext, size: CGSize, geometry: PlotGeometry,
                          data: PlotData, frame: DrawingFrame) {
        let plot = geometry.rect
        let origin = CGPoint(x: plot.minX, y: plot.maxY)
        let axisColour = Color.white.opacity(0.45)
        drawLine(in: context, from: origin, to: CGPoint(x: plot.maxX, y: plot.maxY),
                 fraction: frame.axisProgress, colour: axisColour)
        drawLine(in: context, from: origin, to: CGPoint(x: plot.minX, y: plot.minY),
                 fraction: frame.axisProgress, colour: axisColour)
        drawLabel("Pilotes", in: context, at: CGPoint(x: 0, y: 4), anchor: .leading, opacity: frame.axisProgress)
        drawLabel("Chrono", in: context, at: CGPoint(x: size.width, y: 4), anchor: .trailing, opacity: frame.axisProgress)
        drawLabel("Temps de session", in: context, at: CGPoint(x: plot.midX, y: plot.maxY + 29),
                  opacity: frame.axisProgress)

        for minute in data.minuteTicks {
            let x = geometry.x(minute)
            let fraction = (minute - data.start) / (data.end - data.start)
            let progress = tickProgress(at: fraction, elapsed: frame.elapsed)
            guard progress > 0 else { continue }
            drawLine(in: context, from: CGPoint(x: x, y: plot.maxY), to: CGPoint(x: x, y: plot.minY),
                     fraction: progress)
            let time = HomeSessionArchive.formatted(minute * 60)
            drawLabel(String(time.dropLast(4)), in: context, at: CGPoint(x: x, y: plot.maxY + 11),
                      opacity: min(1, progress * 4))
        }

        drawDurationTicks(in: context, geometry: geometry, data: data, frame: frame)
    }

    private func drawDurationTicks(in context: GraphicsContext, geometry: PlotGeometry,
                                   data: PlotData, frame: DrawingFrame) {
        let plot = geometry.rect
        if data.durationTicks.isEmpty, frame.scaleProgress >= 1 || data.previousDurationTicks.isEmpty {
            for index in 0...4 {
                let fraction = Double(index) / 4
                let position = plot.maxY - plot.height * CGFloat(fraction)
                let progress = tickProgress(at: fraction, elapsed: frame.elapsed)
                drawLine(in: context, from: CGPoint(x: plot.minX, y: position),
                         to: CGPoint(x: plot.maxX, y: position), fraction: progress)
            }
            return
        }

        let previous = Set(data.previousDurationTicks)
        let current = Set(data.durationTicks)
        let ticks = frame.scaleProgress < 1 ? current.union(previous) : current
        for duration in ticks.sorted() {
            let y = geometry.y(duration)
            let position = min(plot.maxY, max(plot.minY, y))
            let distance = abs(y - position)
            let edgeOpacity = unit(1 - Double(distance) / 16)
            let transitionOpacity: Double
            if frame.scaleProgress >= 1 || (previous.contains(duration) && current.contains(duration)) {
                transitionOpacity = 1
            } else if previous.contains(duration) {
                transitionOpacity = 1 - frame.scaleProgress
            } else {
                transitionOpacity = frame.scaleProgress
            }
            let opacity = transitionOpacity * edgeOpacity
            guard opacity > 0 else { continue }
            let fraction = Double((plot.maxY - position) / plot.height)
            let progress = tickProgress(at: fraction, elapsed: frame.elapsed)
            guard progress > 0 else { continue }
            drawLine(in: context, from: CGPoint(x: plot.minX, y: position),
                     to: CGPoint(x: plot.maxX, y: position), fraction: progress, opacity: opacity)
            let time = HomeSessionArchive.formatted(duration)
            let value = zoomed ? time : String(time.dropLast(2))
            drawLabel(value, in: context, at: CGPoint(x: plot.maxX + 6, y: position),
                      anchor: .leading, opacity: min(1, progress * 4) * opacity)
        }
    }

    private func durationTicks(for scale: DurationScale) -> [Double] {
        let step = tickInterval(scale.slowest - scale.fastest)
        return axisTicks(from: scale.fastest, to: scale.slowest, step: step).map { tick in
            (tick * 1_000_000).rounded() / 1_000_000
        }
    }

    private func tickProgress(at fraction: Double, elapsed: TimeInterval) -> Double {
        if reduceMotion { return 1 }
        let delay = axisDuration * fraction
        return unit((elapsed - delay) / gridDuration)
    }

    private func drawDriverLabel(_ code: String, in context: GraphicsContext, x: CGFloat, y: CGFloat,
                                 fontSize: CGFloat, colour: Color, dash: [CGFloat], age: TimeInterval) {
        let appear: Double = reduceMotion ? 1 : unit(age / 0.31)
        if appear > 0 {
            drawLabel(code, in: context, at: CGPoint(x: 0, y: y), anchor: .leading,
                      colour: colour, fontSize: fontSize, opacity: min(1, appear * 4),
                      scale: legendScale(at: appear))
        }
        let keyProgress: Double = reduceMotion ? 1 : unit((age - 0.14) / 0.23)
        guard keyProgress > 0 else { return }
        let start = x - 19
        let end = start + 13 * CGFloat(keyProgress)
        var key = Path()
        key.move(to: CGPoint(x: start, y: y))
        key.addLine(to: CGPoint(x: end, y: y))
        context.stroke(key, with: .color(colour), style: StrokeStyle(lineWidth: 1.5, dash: dash))
    }

    private func drawTrace(_ laps: [Series.Point], in context: GraphicsContext, geometry: PlotGeometry,
                           ranks: [Int], gates: [Double], colour: Color, dash: [CGFloat], frame: DrawingFrame) {
        let levels = 10
        var normal = Array(repeating: Path(), count: levels + 1)
        var gaps = normal
        var dots = normal
        var marks = normal
        var previousNormalEnd: Int?
        var previousBucket: Int?

        func axisOpacity(for rank: Int) -> Double {
            guard frame.axisProgress < 1 else { return 1 }
            let progress = frame.axisProgress - gates[rank]
            return unit(progress * 9)
        }
        func opacityIndex(_ opacity: Double) -> Int {
            let level = opacity * Double(levels)
            return Int(level.rounded(.up))
        }

        for (index, lap) in laps.enumerated() {
            let point = geometry.point(for: lap)
            let rank = ranks[index]
            let pointProgress = (frame.revealPosition - Double(rank)) / frame.fadeSpan
            let dotAlpha = unit(pointProgress) * axisOpacity(for: rank)
            if dotAlpha > 0, geometry.start <= lap.minute, lap.minute <= geometry.end {
                let dot = CGRect(x: point.x - 1.6, y: point.y - 1.6, width: 3.2, height: 3.2)
                let bucket = opacityIndex(dotAlpha)
                dots[bucket].addEllipse(in: dot)
                let before = index > 0 && laps[index - 1].stint == lap.stint
                    ? geometry.point(for: laps[index - 1]) : nil
                let after = index + 1 < laps.count && laps[index + 1].stint == lap.stint
                    ? geometry.point(for: laps[index + 1]) : nil
                appendPointMarks(at: point, before: before, after: after, dashed: !dash.isEmpty,
                                 to: &marks[bucket])
            }
            guard index > 0 else { continue }
            let previous = laps[index - 1]
            guard previous.stint == lap.stint else { continue }
            let lastRank = max(ranks[index - 1], rank)
            let time = frame.revealPosition - Double(lastRank + 1)
            let alpha = unit(time / frame.fadeSpan) * axisOpacity(for: lastRank)
            guard alpha > 0 else { continue }
            let bucket = opacityIndex(alpha)
            let draw = CGFloat(unit(time))
            let from = geometry.point(for: previous)
            let x = from.x + (point.x - from.x) * draw
            let y = from.y + (point.y - from.y) * draw
            let to = CGPoint(x: x, y: y)
            if lap.lapNumber == previous.lapNumber + 1 {
                if previousNormalEnd != index - 1 || previousBucket != bucket {
                    normal[bucket].move(to: from)
                }
                normal[bucket].addLine(to: to)
                previousNormalEnd = draw == 1 ? index : nil
                previousBucket = bucket
            } else {
                gaps[bucket].move(to: from)
                gaps[bucket].addLine(to: to)
            }
        }
        for bucket in 1...levels {
            let alpha = Double(bucket) / Double(levels)
            if !gaps[bucket].isEmpty {
                context.stroke(gaps[bucket], with: .color(colour.opacity(alpha * 0.42)), lineWidth: 0.625)
            }
            if !normal[bucket].isEmpty {
                context.stroke(normal[bucket], with: .color(colour.opacity(alpha * 0.85)),
                               style: StrokeStyle(lineWidth: 1.25, dash: dash))
            }
            if !dots[bucket].isEmpty {
                context.stroke(marks[bucket], with: .color(colour.opacity(alpha * 0.78)), lineWidth: 0.85)
                context.fill(dots[bucket], with: .color(colour.opacity(alpha)))
            }
        }
    }

    private func appendPointMarks(at point: CGPoint, before: CGPoint?, after: CGPoint?,
                                  dashed: Bool, to path: inout Path) {
        func opposite(_ neighbour: CGPoint) -> CGPoint {
            CGPoint(x: 2 * point.x - neighbour.x, y: 2 * point.y - neighbour.y)
        }
        let intervals: [ClosedRange<CGFloat>] = dashed ? [2.0...2.85, 3.75...4.6] : [2.0...4.6]
        for neighbour in [before ?? after.map(opposite), after ?? before.map(opposite)].compactMap({ $0 }) {
            let dx = neighbour.x - point.x
            let dy = neighbour.y - point.y
            let distance = CGFloat(hypot(Double(dx), Double(dy)))
            for interval in intervals {
                let end = min(interval.upperBound, distance / 2)
                guard end > interval.lowerBound else { continue }
                let from = interval.lowerBound / distance
                let to = end / distance
                path.move(to: CGPoint(x: point.x + dx * from, y: point.y + dy * from))
                path.addLine(to: CGPoint(x: point.x + dx * to, y: point.y + dy * to))
            }
        }
    }

    private func unit(_ value: Double) -> Double { min(1, max(0, value)) }

    private func legendScale(at progress: Double) -> CGFloat {
        guard progress < 1 else { return 1 }
        let damping: Double = exp(-5.8 * progress)
        let oscillation: Double = cos(9 * progress)
        let scale: Double = 1 - damping * oscillation
        return CGFloat(max(0.08, scale))
    }

    private func axisTicks(from start: Double, to end: Double, step: Double) -> [Double] {
        guard end > start else { return [start] }
        let inner = stride(from: ceil(start / step) * step, to: end, by: step)
            .filter { $0 > start + step / 3 && $0 < end - step / 3 }
        return [start] + inner + [end]
    }

    fileprivate static func teamStyles(for series: [Series],
                                       standings: [HomeFIADecisions.ChampionshipDriver]) -> [Int: TeamStyle] {
        let ranks = Dictionary(uniqueKeysWithValues: series.compactMap { driver -> (Int, Int)? in
            HomeFIADecisions.championshipPosition(for: driver.driver?.fullName, in: standings)
                .map { (driver.id, $0) }
        })
        var styles: [Int: TeamStyle] = [:]
        for team in Dictionary(grouping: series, by: \.teamKey).values {
            let members = team.sorted { lhs, rhs in
                let leftRank = ranks[lhs.id] ?? Int.max
                let rightRank = ranks[rhs.id] ?? Int.max
                if leftRank != rightRank { return leftRank < rightRank }
                let leftBest = lhs.points.map(\.duration).min() ?? .infinity
                let rightBest = rhs.points.map(\.duration).min() ?? .infinity
                return leftBest == rightBest ? lhs.id < rhs.id : leftBest < rightBest
            }
            let colour = members.lazy.compactMap { Self.teamColour($0.driver?.teamColour) }.first ?? .gray
            for (index, driver) in members.enumerated() {
                styles[driver.id] = TeamStyle(colour: colour, dashed: index > 0)
            }
        }
        return styles
    }

    private func tickInterval(_ range: Double) -> Double {
        let rough = max(0.01, range / 5)
        let base = pow(10, floor(log10(rough)))
        let step = rough / base
        return base * (step <= 1 ? 1 : step <= 2 ? 2 : step <= 5 ? 5 : 10)
    }

}

private struct HomeLapPerformanceView: View {
    typealias Series = HomeSessionArchive.LapTimeSeries

    let series: [Series]
    let pitWindowBoundaries: [Double]
    let sessionKey: Int?
    let motion: SessionMotion?

    @Binding var entrance: HomeLapChartEntrance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animating = false
    @State private var outgoingColumns: [DriverColumn] = []

    enum SessionMotion: Equatable {
        case folding(Date, previousArrival: Date?)
        case arriving(Date)
    }

    static let foldDuration: TimeInterval = 0.55
    private static let labelRollDuration: TimeInterval = 0.24
    private static let labelRollStagger: TimeInterval = 0.23
    private static let rollDuration = labelRollDuration + labelRollStagger

    private enum Filter: Equatable {
        case all, compound(String), phase(Int)

        func includes(_ point: Series.Point, boundaries: [Double]) -> Bool {
            switch self {
            case .all: true
            case .compound(let tyre): point.compound == tyre
            case .phase(let number): boundaries.prefix { $0 <= point.minute }.count + 1 == number
            }
        }
    }

    private struct DriverColumn {
        let code: String
        let colour: Color
        let sessionMean: Double
        let distribution: Distribution?
    }

    private struct Distribution {
        let fastest: Double
        let slowest: Double
        let lower: Double
        let upper: Double
        let mean: Double
    }

    @State private var filter: Filter = .all
    @State private var coverage = 50

    var body: some View {
        let points = series.flatMap(\.points)
        let compounds = Set(points.compactMap(\.compound)).sorted()
        let columns = makeColumns()
        VStack(alignment: .leading, spacing: 6) {
            Text("Comparaison des performances")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            chart(columns)
            if case .phase = filter {
                let times = pitWindowBoundaries.map {
                    String(HomeSessionArchive.formatted($0 * 60).dropLast(4))
                }.joined(separator: " / ")
                Text("Passages médians aux stands · \(times)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Menu {
                    Picker("Intervalle central", selection: $coverage.homeHapticSelection) {
                        ForEach([50, 68, 80, 90, 95, 99], id: \.self) { value in
                            Text("\(value) %").tag(value)
                        }
                    }
                } label: {
                    controlLabel("\(coverage) %", icon: "chart.bar")
                }
                if !compounds.isEmpty {
                    Menu {
                        Button("Sans filtre de gomme") {
                            guard case .compound = filter else { return }
                            HomeHaptics.selection()
                            filter = .all
                        }
                        ForEach(compounds, id: \.self) { tyre in
                            Button {
                                guard filter != .compound(tyre) else { return }
                                HomeHaptics.selection()
                                filter = .compound(tyre)
                            } label: {
                                optionLabel(HomeLapTimesCard.compoundName(tyre), selected: filter == .compound(tyre))
                            }
                        }
                    } label: {
                        controlLabel(compoundTitle, icon: "circle.circle")
                    }
                }
                Menu {
                    Button("Sans filtre de relais") {
                        guard case .phase = filter else { return }
                        HomeHaptics.selection()
                        filter = .all
                    }
                    ForEach(1...(pitWindowBoundaries.count + 1), id: \.self) { phase in
                        Button {
                            guard filter != .phase(phase) else { return }
                            HomeHaptics.selection()
                            filter = .phase(phase)
                        } label: {
                            optionLabel("Relais \(phase)", selected: filter == .phase(phase))
                        }
                    }
                } label: {
                    controlLabel(stintTitle, icon: "flag")
                }
                .disabled(pitWindowBoundaries.isEmpty)
                .accessibilityHint(pitWindowBoundaries.isEmpty ? "Aucun passage aux stands horodaté." : "")
            }
            .tint(.white)
            .modifier(HomeCircuitFooterClearance())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: sessionKey) {
            filter = .all
            coverage = 50
        }
        .onChange(of: motion) {
            if case .some(.folding) = motion { outgoingColumns = columns }
        }
        .task(id: motion) { await playAnimation() }
    }

    private var compoundTitle: String {
        if case .compound(let tyre) = filter { return HomeLapTimesCard.compoundName(tyre) }
        return "Pneus"
    }

    private var stintTitle: String {
        if case .phase(let number) = filter { return "Relais \(number)" }
        return "Relais"
    }

    private func controlLabel(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 9)
            .frame(height: 38)
            .modifier(HomeGlass(radius: 19))
    }

    @ViewBuilder
    private func optionLabel(_ title: String, selected: Bool) -> some View {
        if selected { Label(title, systemImage: "checkmark") }
        else { Text(title) }
    }

    private func makeColumns() -> [DriverColumn] {
        let tail = (1 - Double(coverage) / 100) / 2
        return series.map { driver in
            let times = driver.points.filter { filter.includes($0, boundaries: pitWindowBoundaries) }
                .map(\.duration).sorted()
            let distribution: Distribution?
            if let fastest = times.first, let slowest = times.last {
                distribution = Distribution(fastest: fastest, slowest: slowest,
                                            lower: quantile(tail, in: times), upper: quantile(1 - tail, in: times),
                                            mean: times.reduce(0, +) / Double(times.count))
            } else {
                distribution = nil
            }
            let sessionMean = driver.points.isEmpty ? Double.infinity
                : driver.points.reduce(0) { $0 + $1.duration } / Double(driver.points.count)
            return DriverColumn(code: driver.code,
                                colour: HomeLapTimesChart.teamColour(driver.driver?.teamColour) ?? .gray,
                                sessionMean: sessionMean, distribution: distribution)
        }.sorted { $0.sessionMean == $1.sessionMean ? $0.code < $1.code : $0.sessionMean < $1.sessionMean }
    }

    private func quantile(_ fraction: Double, in times: [Double]) -> Double {
        let index = Double(times.count - 1) * fraction
        let lower = Int(index.rounded(.down))
        let upper = Int(index.rounded(.up))
        return times[lower] + (times[upper] - times[lower]) * (index - Double(lower))
    }

    private struct Reveal {
        let elapsed: TimeInterval
        let count: Int

        static let labelsStart: TimeInterval = 0.21
        static let meanDelay: TimeInterval = 0.13
        static let whiskerDelay: TimeInterval = 0.24
        static let boxDelay: TimeInterval = 0.42
        static let boxDuration: TimeInterval = 0.27
        static let dataStart: TimeInterval = labelsStart + meanDelay

        private var columnInterval: TimeInterval {
            min(0.045, 0.38 / Double(max(1, count - 1)))
        }

        var duration: TimeInterval {
            labelStart(for: max(0, count - 1)) + Self.boxDelay + Self.boxDuration
        }

        func labelStart(for index: Int) -> TimeInterval {
            Self.labelsStart + Double(index) * columnInterval
        }

        func progress(after start: TimeInterval, over duration: TimeInterval) -> Double {
            min(1, max(0, (elapsed - start) / duration))
        }
    }

    private struct ChartGeometry {
        let rect: CGRect
        let fastest: Double
        let slowest: Double
        let pitch: CGFloat

        func y(_ time: Double) -> CGFloat {
            guard slowest > fastest else { return rect.midY }
            let fraction = (time - fastest) / (slowest - fastest)
            return rect.maxY - rect.height * CGFloat(fraction)
        }
    }

    private struct ChartFrame {
        let chrome: Reveal
        let data: Reveal
        var rollElapsed: TimeInterval? = nil
    }

    private func playAnimation() async {
        let now = Date.now
        if entrance.performance == nil { entrance.performance = now }
        let duration = Reveal(elapsed: 0, count: series.count).duration
        let end: Date
        switch motion {
        case .some(.folding(let start, _)):
            end = start.addingTimeInterval(Self.foldDuration)
        case .some(.arriving(let start)):
            end = start.addingTimeInterval(Self.rollDuration + duration - Reveal.dataStart)
        case nil:
            end = (entrance.performance ?? now).addingTimeInterval(duration)
        }
        let remaining = end.timeIntervalSince(now)
        animating = !reduceMotion && remaining > 0
        if animating {
            do { try await Task.sleep(for: .seconds(remaining)) }
            catch { return }
        }
        guard !Task.isCancelled else { return }
        animating = false
        if case .some(.folding) = motion { return }
        outgoingColumns = []
    }

    private func chartFrame(at now: Date, count: Int) -> ChartFrame {
        let complete = Reveal(elapsed: .infinity, count: count)
        if reduceMotion { return ChartFrame(chrome: complete, data: complete) }
        let intro = entrance.performance ?? now
        switch motion {
        case .some(.folding(let start, let previousArrival)):
            let shown: TimeInterval
            if let previousArrival {
                shown = start.timeIntervalSince(previousArrival) - Self.rollDuration + Reveal.dataStart
            } else {
                shown = start.timeIntervalSince(intro)
            }
            let from = max(Reveal.dataStart, min(complete.duration, shown))
            let progress = min(1, max(0, now.timeIntervalSince(start) / Self.foldDuration))
            let elapsed = Reveal.dataStart + (from - Reveal.dataStart) * (1 - progress)
            return ChartFrame(chrome: complete, data: Reveal(elapsed: elapsed, count: count))
        case .some(.arriving(let start)):
            let elapsed = now.timeIntervalSince(start)
            let dataTime = elapsed - Self.rollDuration + Reveal.dataStart
            return ChartFrame(chrome: complete, data: Reveal(elapsed: dataTime, count: count),
                              rollElapsed: elapsed < Self.rollDuration ? elapsed : nil)
        case nil:
            let reveal = Reveal(elapsed: now.timeIntervalSince(intro), count: count)
            return ChartFrame(chrome: reveal, data: reveal)
        }
    }

    private func chart(_ columns: [DriverColumn]) -> some View {
        let distributions = columns.compactMap(\.distribution)
        let fastest = distributions.map(\.fastest).min() ?? 0
        let slowest = distributions.map(\.slowest).max() ?? fastest
        let paused = !animating || reduceMotion
        let schedule: AnimationTimelineSchedule = .animation(minimumInterval: 1.0 / 60.0, paused: paused)
        return SwiftUI.TimelineView(schedule) { timeline in
            let now: Date = paused ? Date.now : timeline.date
            let frame = chartFrame(at: now, count: columns.count)
            Canvas { context, size in
                drawChart(columns, in: context, size: size, fastest: fastest, slowest: slowest,
                          hasData: !distributions.isEmpty, frame: frame)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel("Temps au tour par pilote, des plus rapides aux plus lents")
        .accessibilityValue(columns.map { driver in
            guard let distribution = driver.distribution else { return "\(driver.code), aucun tour" }
            return "\(driver.code), moyenne \(HomeSessionArchive.formatted(distribution.mean))"
        }.joined(separator: ". "))
    }

    private func drawChart(_ columns: [DriverColumn], in context: GraphicsContext, size: CGSize,
                           fastest: Double, slowest: Double, hasData: Bool, frame: ChartFrame) {
        let plot = CGRect(x: 4, y: 8, width: size.width - 54, height: size.height - 41)
        guard plot.width > 0, plot.height > 0 else { return }
        let pitch = plot.width / CGFloat(max(1, columns.count))
        let geometry = ChartGeometry(rect: plot, fastest: fastest, slowest: slowest, pitch: pitch)

        if hasData {
            drawGraduations(in: context, geometry: geometry, reveal: frame.chrome)
        } else if frame.rollElapsed == nil {
            let message: LocalizedStringKey = columns.isEmpty ? "Aucun pilote disponible." : "Aucun tour pour ce filtre"
            context.draw(Text(message).font(.footnote).foregroundColor(.secondary),
                         at: CGPoint(x: plot.midX, y: plot.midY))
        }

        if let elapsed = frame.rollElapsed {
            drawRollingLabels(columns, in: context, plot: plot, elapsed: elapsed)
        } else {
            drawLabels(columns, in: context, plot: plot, reveal: frame.chrome)
        }

        for (index, driver) in columns.enumerated() {
            guard let distribution = driver.distribution else { continue }
            let x = plot.minX + (CGFloat(index) + 0.5) * pitch
            let start = frame.data.labelStart(for: index)
            drawDistribution(distribution, in: context, geometry: geometry, x: x,
                             colour: driver.colour, start: start, reveal: frame.data)
        }
    }

    private func drawRollingLabels(_ columns: [DriverColumn], in context: GraphicsContext,
                                   plot: CGRect, elapsed: TimeInterval) {
        let band = CGRect(x: plot.minX - 2, y: plot.maxY + 3, width: plot.width + 4, height: 36)
        var clipped = context
        clipped.clip(to: Path(band))
        let complete = Reveal(elapsed: .infinity, count: columns.count)

        func offset(for index: Int, count: Int) -> CGFloat {
            let position = Double(index) / Double(max(1, count - 1))
            let delay = position * Self.labelRollStagger
            let t = min(1, max(0, (elapsed - delay) / Self.labelRollDuration))
            return band.height * CGFloat(t * t * (3 - 2 * t))
        }

        drawLabels(outgoingColumns, in: clipped, plot: plot, reveal: complete) { index in
            offset(for: index, count: outgoingColumns.count)
        }
        drawLabels(columns, in: clipped, plot: plot, reveal: complete) { index in
            offset(for: index, count: columns.count) - band.height
        }
    }

    private func drawLabels(_ columns: [DriverColumn], in context: GraphicsContext, plot: CGRect,
                            reveal: Reveal, offset: (Int) -> CGFloat = { _ in 0 }) {
        guard !columns.isEmpty else { return }
        let pitch = plot.width / CGFloat(columns.count)
        for (index, driver) in columns.enumerated() {
            let x = plot.minX + (CGFloat(index) + 0.5) * pitch
            let start = reveal.labelStart(for: index)
            let progress = reveal.progress(after: start, over: 0.22)
            let origin = CGPoint(x: x, y: plot.maxY + 5 + offset(index))
            drawDriverLabel(driver, in: context, at: origin, pitch: pitch, progress: progress)
        }
    }

    private func drawGraduations(in context: GraphicsContext, geometry: ChartGeometry, reveal: Reveal) {
        let plot = geometry.rect
        let fractions: [Double] = geometry.slowest == geometry.fastest ? [0] : [0, 0.25, 0.5, 0.75, 1]
        for (index, fraction) in fractions.enumerated() {
            let start = Double(index) * 0.035
            let progress = reveal.progress(after: start, over: 0.19)
            guard progress > 0 else { continue }
            let time = geometry.fastest + (geometry.slowest - geometry.fastest) * fraction
            let level = geometry.y(time)
            let edge = plot.minX + plot.width * CGFloat(progress)
            strokeLine(from: CGPoint(x: plot.minX, y: level), to: CGPoint(x: edge, y: level),
                       in: context, colour: .white.opacity(0.12))
            let opacity = reveal.progress(after: start + 0.14, over: 0.10)
            let label = Text(verbatim: HomeSessionArchive.formatted(time))
                .font(.system(size: 8, design: .monospaced)).foregroundColor(.secondary)
            var layer = context
            layer.opacity = opacity
            layer.draw(layer.resolve(label), at: CGPoint(x: plot.maxX + 5, y: level), anchor: .leading)
        }
    }

    private func drawDriverLabel(_ driver: DriverColumn, in context: GraphicsContext,
                                 at origin: CGPoint, pitch: CGFloat, progress: Double) {
        guard progress > 0 else { return }
        let label = Text(verbatim: driver.code)
            .font(.system(size: min(9, pitch * 0.88), weight: .medium, design: .monospaced))
            .foregroundColor(driver.colour)
        let decay = exp(-5.8 * progress)
        let bounce = cos(9 * progress)
        let scale: CGFloat = progress == 1 ? 1 : CGFloat(max(0.08, 1 - decay * bounce))
        var layer = context
        layer.opacity = min(1, progress * 4)
        layer.translateBy(x: origin.x, y: origin.y)
        layer.rotate(by: .degrees(90))
        layer.scaleBy(x: scale, y: scale)
        layer.draw(layer.resolve(label), at: .zero, anchor: .leading)
    }

    private func drawDistribution(_ distribution: Distribution, in context: GraphicsContext,
                                  geometry: ChartGeometry, x: CGFloat, colour: Color,
                                  start: TimeInterval, reveal: Reveal) {
        let meanProgress = reveal.progress(after: start + Reveal.meanDelay, over: 0.16)
        guard meanProgress > 0 else { return }
        let halfBox = min(8, geometry.pitch * 0.34)
        let mean = geometry.y(distribution.mean)
        let whiskerProgress = reveal.progress(after: start + Reveal.whiskerDelay, over: 0.25)
        let boxProgress = reveal.progress(after: start + Reveal.boxDelay, over: Reveal.boxDuration)
        if whiskerProgress > 0 {
            drawWhiskers(in: context, x: x, mean: mean,
                         upper: geometry.y(distribution.slowest), lower: geometry.y(distribution.fastest),
                         cap: halfBox * 0.58, colour: colour, progress: whiskerProgress)
        }
        if boxProgress > 0 {
            let upper = geometry.y(distribution.upper)
            let lower = geometry.y(distribution.lower)
            drawBox(in: context, x: x, mean: mean, upper: upper, lower: lower,
                    halfWidth: halfBox, colour: colour, progress: boxProgress)
        }
        let meanLeft = x - halfBox
        let meanRight = meanLeft + 2 * halfBox * CGFloat(meanProgress)
        strokeLine(from: CGPoint(x: meanLeft, y: mean), to: CGPoint(x: meanRight, y: mean),
                   in: context, colour: .white, width: 2)
    }

    private func drawWhiskers(in context: GraphicsContext, x: CGFloat, mean: CGFloat,
                              upper: CGFloat, lower: CGFloat, cap: CGFloat, colour: Color, progress: Double) {
        let capProgress = max(0, (progress - 0.8) / 0.2)
        let capWidth = cap * CGFloat(capProgress)
        let amount = CGFloat(progress)
        let top = mean + (upper - mean) * amount
        let bottom = mean + (lower - mean) * amount
        strokeLine(from: CGPoint(x: x, y: top), to: CGPoint(x: x, y: bottom),
                   in: context, colour: colour, width: 1.25)
        if capWidth > 0 {
            for level in [top, bottom] {
                strokeLine(from: CGPoint(x: x - capWidth, y: level), to: CGPoint(x: x + capWidth, y: level),
                           in: context, colour: colour)
            }
        }
    }

    private func drawBox(in context: GraphicsContext, x: CGFloat, mean: CGFloat, upper: CGFloat, lower: CGFloat,
                         halfWidth: CGFloat, colour: Color, progress: Double) {
        let amount = CGFloat(progress)
        let top = mean + (upper - mean) * amount
        let bottom = mean + (lower - mean) * amount
        let height = max(2 * amount, bottom - top)
        let width = 2 * halfWidth * amount
        let box = Path(CGRect(x: x - width / 2, y: (top + bottom - height) / 2, width: width, height: height))
        context.fill(box, with: .color(colour.opacity(0.55 * progress)))
        context.stroke(box, with: .color(colour.opacity(progress)), lineWidth: 1)
    }

    private func strokeLine(from: CGPoint, to: CGPoint, in context: GraphicsContext, colour: Color, width: CGFloat = 1) {
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        context.stroke(path, with: .color(colour), lineWidth: width)
    }
}

private struct HomeTyreEvolutionCard: View {
    typealias Archive = HomeSessionArchive

    nonisolated struct Dataset: Sendable {
        let session: Archive.Session
        let data: Archive.LapTimeChartData
    }

    let loading: Bool
    @Binding var cache: Cache
    @Binding var entrance: HomeLapChartEntrance

    struct Load: Equatable {
        let sessions: [Int]
        let attempt: Int
    }

    struct Cache {
        var datasets: [Dataset] = []
        var completed: Load?
        var missing: [String] = []
        var attempt = 0
        var adjustsPace = true
        var selectedDriver: Int?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !cache.missing.isEmpty && !loading {
                HStack {
                    Text("Sessions indisponibles · " + cache.missing.joined(separator: ", "))
                        .font(.caption2).foregroundStyle(.secondary)
                    Button("Réessayer") {
                        HomeHaptics.selection()
                        cache.attempt += 1
                    }.font(.caption2)
                }
            }
            if cache.datasets.contains(where: { !$0.data.raceControlAvailable }) {
                Text("Drapeaux indisponibles pour certaines sessions.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            HomeTyreEvolutionView(datasets: cache.datasets, loading: loading, entrance: $entrance,
                                  adjustsPace: $cache.adjustsPace, selectedDriver: $cache.selectedDriver)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    static func load(_ requested: [Archive.Session], serverURL server: URL) async -> [Dataset] {
        let loaded = await withTaskGroup(of: Dataset?.self, returning: [Dataset].self) { group in
            for session in requested {
                group.addTask {
                    guard let data = try? await Archive.lapTimes(for: session, serverURL: server,
                                                                 onDrivers: { _ in }) else { return nil }
                    return Dataset(session: session, data: data)
                }
            }
            var results: [Dataset] = []
            for await dataset in group {
                if let dataset { results.append(dataset) }
            }
            return results.sorted { $0.session.dateStart < $1.session.dateStart }
        }
        return loaded
    }
}

private struct HomeTyreEvolutionView: View {
    typealias LapSeries = HomeSessionArchive.LapTimeSeries

    let datasets: [HomeTyreEvolutionCard.Dataset]
    let loading: Bool
    @Binding var entrance: HomeLapChartEntrance

    private var session: HomeSessionArchive.Session? { datasets.first?.session }

    private var series: [LapSeries] {
        let drivers = datasets.flatMap { $0.data.series }
        return Dictionary(grouping: drivers, by: \.id).values.compactMap { entries -> LapSeries? in
            guard let driver = entries.first else { return nil }
            return LapSeries(id: driver.id, driver: entries.compactMap(\.driver).first,
                             points: entries.flatMap(\.points))
        }
    }

    @Binding var adjustsPace: Bool
    @Binding var selectedDriver: Int?

    private struct Sample {
        let session: Int
        let driver: Int
        let compound: String
        let age: Int
        let absoluteLap: Int
        let minute: Double
        let duration: Double
    }

    private struct SessionGroup: Hashable {
        let session: Int
        let group: Int
    }

    private struct TyreAgeGroup: Hashable {
        let compound: String
        let band: Int
    }

    private var fuelGainPerLap: Double {
        guard let session, session.usesFinishOrder else { return 0 }
        let year = session.year ?? Int(session.dateStart.prefix(4)) ?? 2026
        // Repères de 100 kg (ancienne génération) et 70 kg (2026) sur 60 tours,
        // pour une sensibilité à la masse d'environ 0,03 s/kg.
        return year >= 2026 ? 0.035 : 0.050
    }

    var body: some View {
        let trends = tyreTrends()
        let deltas = trends.flatMap { trace in
            trace.points.map(\.value) + (trace.trend?.extrema ?? [])
        }
        let lower = min(0, deltas.min() ?? 0)
        let upper = max(0, deltas.max() ?? 0)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Évolution des gommes")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    HomeHaptics.selection()
                    adjustsPace.toggle()
                } label: {
                    Text(adjustsPace ? "Ajusté" : "Brut")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .modifier(HomeGlass(radius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(adjustsPace ? "Afficher les chronos bruts" : "Afficher les chronos ajustés")
            }
            let step = upper - lower > 4 ? 1.0 : 0.5
            let lowTick = floor(lower / step) * step
            let highTick = max(lowTick + step, ceil(upper / step) * step)
            let ticks = trends.isEmpty ? [-1.0, -0.5, 0, 0.5, 1]
                : Array(stride(from: lowTick, through: highTick, by: step))
            HomeLapTrendChart(series: trends, firstLap: 1, verticalTicks: ticks,
                              axisTitle: "Tour relatif dans le relais", zeroLine: 0,
                              lapTickInterval: 5, legendBelow: true, animatesEntrance: true,
                              animationStart: entrance.tyres, loading: loading && datasets.isEmpty) { value in
                abs(value) < 0.001 ? "0,0 s" : String(format: "%+.1f s", value)
            }
            driverMenu
                .modifier(HomeTyreEntry(start: entrance.tyres, delay: 0.04, offset: CGSize(width: 0, height: 18)))
                .modifier(HomeCircuitFooterClearance())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            if entrance.tyres == nil { entrance.tyres = .now }
        }
    }

    private var driverMenu: some View {
        let drivers = series.filter { !$0.points.isEmpty }.sorted { $0.code < $1.code }
        let label = drivers.first { $0.id == selectedDriver }?.code ?? "Tous les pilotes"
        return Menu {
            Picker("Pilote", selection: $selectedDriver.homeHapticSelection) {
                Text("Tous les pilotes").tag(nil as Int?)
                ForEach(drivers) { driver in
                    Text(driver.driver?.fullName ?? driver.code).tag(Optional(driver.id))
                }
            }
        } label: {
            Label(label, systemImage: "person.crop.circle")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .frame(height: 38)
                .modifier(HomeGlass(radius: 19))
        }
        .tint(.white)
    }

    private func tyreTrends() -> [HomeLapTrendChart.Series] {
        var lapsForChart: [Sample] = []
        for dataset in datasets {
            for driver in dataset.data.series {
                for stint in Dictionary(grouping: driver.points, by: \.stint).values {
                    let laps = stint.sorted { $0.lapNumber < $1.lapNumber }
                    guard laps.count > 1, let first = laps.first,
                          let compound = first.compound,
                          laps.contains(where: { $0.freshTyres == true }),
                          !laps.contains(where: { $0.freshTyres == false }) else { continue }
                    let sameCompound = laps.filter { $0.compound == compound }
                    guard sameCompound.count > 1 else { continue }
                    for lap in sameCompound {
                        let relativeLap = lap.lapNumber - first.lapNumber + 1
                        lapsForChart.append(Sample(session: dataset.session.sessionKey, driver: driver.id,
                                                   compound: compound, age: relativeLap,
                                                   absoluteLap: lap.lapNumber, minute: lap.minute,
                                                   duration: lap.duration))
                    }
                }
            }
        }
        guard !lapsForChart.isEmpty else { return [] }
        let times = adjustsPace ? adjustedTimes(lapsForChart) : lapsForChart.map(\.duration)
        let reference = times.reduce(0, +) / Double(times.count)
        var samples: [String: [Int: [Double]]] = [:]
        for (lap, time) in zip(lapsForChart, times) where selectedDriver == nil || lap.driver == selectedDriver {
            samples[lap.compound, default: [:]][lap.age, default: []].append(time)
        }
        let order = ["HARD", "MEDIUM", "SOFT", "SUPERSOFT", "ULTRASOFT", "HYPERSOFT", "INTERMEDIATE", "WET"]
        let compounds = samples.keys.sorted { left, right in
            let a = order.firstIndex(of: left) ?? order.count
            let b = order.firstIndex(of: right) ?? order.count
            return a == b ? left < right : a < b
        }
        return compounds.map { compound in
            let byAge = samples[compound] ?? [:]
            let points = byAge.keys.sorted().compactMap { lap -> HomeLapTrendChart.Point? in
                guard let values = byAge[lap]?.sorted(), !values.isEmpty else { return nil }
                let median = (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
                return HomeLapTrendChart.Point(lap: lap, value: median - reference)
            }
            let trend = fittedTrend(points, samples: byAge, minimumStints: selectedDriver == nil ? 3 : 1)
            let label: String
            switch compound {
            case "INTERMEDIATE": label = "Inter"
            case "WET": label = "Wet"
            default: label = HomeLapTimesCard.compoundName(compound)
            }
            return HomeLapTrendChart.Series(id: compound, label: label,
                                            colour: tyreColour(compound), dashed: false, points: points,
                                            trend: trend)
        }
    }

    private func adjustedTimes(_ laps: [Sample]) -> [Double] {
        let fuelCorrected = laps.map { lap in
            lap.duration + fuelGainPerLap * Double(max(0, lap.absoluteLap - 1))
        }
        // En course, une correction libre par phase absorberait le gain carburant.
        // En essais libres, chaque séance conserve sa propre correction de rythme.
        let driverGroups = Dictionary(grouping: laps.indices) {
            SessionGroup(session: laps[$0].session, group: laps[$0].driver)
        }
        let phaseGroups = session?.usesFinishOrder == true ? [SessionGroup: [Int]]()
            : Dictionary(grouping: laps.indices) {
                SessionGroup(session: laps[$0].session, group: Int(laps[$0].minute / 5))
            }
        let tyreGroups = Dictionary(grouping: laps.indices) { index in
            TyreAgeGroup(compound: laps[index].compound, band: (laps[index].age - 1) / 5)
        }
        let groups = [Array(driverGroups.values), Array(phaseGroups.values), Array(tyreGroups.values)]
        let mean = fuelCorrected.reduce(0, +) / Double(fuelCorrected.count)
        let targets = fuelCorrected.map { $0 - mean }
        var effects = Array(repeating: Array(repeating: 0.0, count: laps.count), count: groups.count)

        for _ in 0..<20 {
            for component in groups.indices {
                for indices in groups[component] {
                    let sum = indices.reduce(0.0) { sum, index in
                        let other = effects.indices.reduce(0.0) { value, candidate in
                            value + (candidate == component ? 0 : effects[candidate][index])
                        }
                        return sum + targets[index] - other
                    }
                    // Rapprocher de zéro les corrections estimées sur peu de tours.
                    let estimate = sum / (Double(indices.count) + 3)
                    for index in indices { effects[component][index] = estimate }
                }
            }
        }
        return laps.indices.map { index in
            fuelCorrected[index] - effects[0][index] - effects[1][index]
        }
    }

    private func fittedTrend(_ points: [HomeLapTrendChart.Point],
                             samples: [Int: [Double]], minimumStints: Int) -> HomeLapTrendChart.Polynomial? {
        let supported = points.filter { (samples[$0.lap]?.count ?? 0) >= minimumStints }
        guard let first = points.first, let last = points.last, first.lap < last.lap else { return nil }

        var ranges: [ClosedRange<Int>] = []
        if let firstSupported = supported.first {
            var start = firstSupported.lap
            var previous = start
            for point in supported.dropFirst() {
                if point.lap > previous + 1 {
                    if start < previous { ranges.append(start...previous) }
                    start = point.lap
                }
                previous = point.lap
            }
            if start < previous { ranges.append(start...previous) }
        }

        // Normaliser les tours stabilise la résolution du système des moindres carrés.
        let centre = (Double(first.lap) + Double(last.lap)) / 2
        let scale = (Double(last.lap) - Double(first.lap)) / 2
        let degree = points.count >= 6 ? 3 : min(2, points.count - 1)
        let observations = points.map { point in
            let x = (Double(point.lap) - centre) / scale
            let powers = [1.0, x, x * x, x * x * x]
            let basis = Array(powers.prefix(degree + 1))
            return (basis: basis, y: point.value)
        }
        let initialWeights = points.map { point in
            let count = samples[point.lap]?.count ?? 0
            return sqrt(Double(count)) * (count >= minimumStints ? 1 : 0.35)
        }
        var weights = initialWeights
        var fit: HomeLapTrendChart.Polynomial?
        for _ in 0..<4 {
            guard let coefficients = fitPolynomial(observations, weights: weights, degree: degree) else { break }
            let polynomial = HomeLapTrendChart.Polynomial(centre: centre, scale: scale,
                cubic: degree == 3 ? coefficients[3] : 0, quadratic: degree >= 2 ? coefficients[2] : 0,
                linear: coefficients[1], constant: coefficients[0], domain: first.lap...last.lap,
                supportedRanges: ranges)
            fit = polynomial

            // Réduire l'influence d'un pic isolé sans supprimer sa mesure du graphe.
            let residuals = zip(points, observations).map { point, observation in
                abs(observation.y - polynomial.value(at: Double(point.lap)))
            }
            let sorted = residuals.sorted()
            let median = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
            let threshold = max(0.05, 2 * median)
            weights = zip(initialWeights, residuals).map { weight, residual in
                residual <= threshold ? weight : weight * threshold / residual
            }
        }
        return fit
    }

    private func fitPolynomial(_ observations: [(basis: [Double], y: Double)],
                               weights: [Double], degree: Int) -> [Double]? {
        let count = degree + 1
        var system = Array(repeating: Array(repeating: 0.0, count: count + 1), count: count)
        for (sample, weight) in zip(observations, weights) {
            for row in 0..<count {
                let weighted = weight * sample.basis[row]
                for column in 0..<count { system[row][column] += weighted * sample.basis[column] }
                system[row][count] += weighted * sample.y
            }
        }
        for column in 0..<count {
            var pivot = column
            for row in (column + 1)..<count where abs(system[row][column]) > abs(system[pivot][column]) {
                pivot = row
            }
            system.swapAt(column, pivot)
            let divisor = system[column][column]
            guard abs(divisor) > 1e-10 else { return nil }
            for index in column...count { system[column][index] /= divisor }
            let pivotRow = system[column]
            for row in 0..<count where row != column {
                let factor = system[row][column]
                for index in column...count { system[row][index] -= factor * pivotRow[index] }
            }
        }
        return system.map { $0[count] }
    }

    private func tyreColour(_ compound: String) -> Color {
        switch compound {
        case "SOFT": .red
        case "MEDIUM": .yellow
        case "HARD": .white
        case "INTERMEDIATE": .green
        case "WET": .blue
        case "SUPERSOFT": .pink
        case "ULTRASOFT": .purple
        case "HYPERSOFT": .orange
        default: .gray
        }
    }
}

private enum HomePositionChartMode: String {
    case position = "Position"
    case time = "Temps"

    func value(of point: HomeSessionArchive.PositionHistory.Point) -> Double? {
        switch self {
        case .position: Double(point.rank)
        case .time: point.gap
        }
    }
}

private struct HomeTrackPositionsView: View {
    static let loadingDelay: Duration = .seconds(3)

    typealias Archive = HomeSessionArchive
    typealias History = Archive.PositionHistory

    let session: Archive.Session
    let serverURL: URL
    let documents: [HomeFIADecisions.Document]
    let standings: [HomeFIADecisions.ChampionshipDriver]
    let mode: HomePositionChartMode
    let axisSpace: String
    @Binding var zoomed: Bool
    @Binding var timelineBounds: CGRect?

    @State private var history: History?
    @State private var details: Archive.PositionDetails?
    @State private var failed = false
    @State private var showLoading = false
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !session.supportsPositionHistory {
                ContentUnavailableView("Positions en piste", systemImage: "flag",
                                       description: Text("Sélectionne une qualification, un sprint ou une course."))
                    .frame(maxHeight: .infinity)
            } else if failed {
                Text("Positions indisponibles.").font(.footnote).foregroundStyle(.secondary)
                Button("Réessayer") {
                    HomeHaptics.selection()
                    attempt += 1
                }.font(.caption)
            } else {
                HomePositionHistoryChart(history: history ?? .loading(for: session), ready: history != nil,
                                         details: details, standings: standings, mode: mode,
                                         axisSpace: axisSpace, zoomed: $zoomed, timelineBounds: $timelineBounds)
                    .modifier(HomeCircuitFooterClearance())
                    .overlay { chartStatus }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: attempt) { await load() }
        .task(id: history == nil && !failed) {
            showLoading = false
            guard history == nil, !failed else { return }
            do { try await Task.sleep(for: Self.loadingDelay) }
            catch { return }
            if !Task.isCancelled { showLoading = true }
        }
    }

    @ViewBuilder
    private var chartStatus: some View {
        if let history {
            if history.traces.isEmpty {
                Text("Aucune position horodatée").font(.footnote).foregroundStyle(.secondary)
            } else if mode == .time, !history.traces.contains(where: { trace in
                trace.timePoints.contains { $0.x > 0 && $0.gap != nil }
            }) {
                Text("Écarts chronométrés indisponibles.").font(.footnote).foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
        } else if showLoading {
            ProgressView().accessibilityLabel("Chargement des positions")
                .allowsHitTesting(false)
        }
    }

    private func load() async {
        zoomed = false
        guard session.supportsPositionHistory else { return }
        failed = false
        do {
            let loaded = try await Archive.positionHistory(for: session, serverURL: serverURL, documents: documents)
            try Task.checkCancellation()
            history = loaded
            let timing = await Archive.positionDetails(for: session, serverURL: serverURL, history: loaded)
            if !Task.isCancelled { details = timing }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

private struct HomePositionHistoryChart: View {
    typealias Archive = HomeSessionArchive
    typealias History = Archive.PositionHistory
    typealias PanMotion = HomeLapTimesChart.PanMotion

    let history: History
    let ready: Bool
    let details: Archive.PositionDetails?
    let standings: [HomeFIADecisions.ChampionshipDriver]
    let mode: HomePositionChartMode
    let axisSpace: String
    @Binding var zoomed: Bool
    @Binding var timelineBounds: CGRect?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var intro: Date?
    @State private var readyAt: Date?
    @State private var gridSettled = false
    @State private var skip: Skip?
    @State private var hasPlayed = false
    @State private var pan: PanMotion?
    @State private var panStart = 0.0
    @State private var zoomFactor = 1.0
    @State private var verticalWindow = 0.0...1.0
    @GestureState private var gesture = ViewportGesture()
    @State private var muted: Set<Int> = []
    @State private var fades: [Int: Fade] = [:]
    @State private var verticalFade: VerticalFade?
    @State private var timelineDragWindow: ClosedRange<Double>?
    @State private var timelineHapticLap: Int?
    @State private var timelineCoasting = false
    @State private var rankResolution: DetailLevel = .lap
    @State private var rankMorph: RankMorph?

    private typealias DetailLevel = Archive.PositionDetails.Resolution

    private enum FlagKind {
        case yellow, red, safetyCar, virtualSafetyCar

        init?(_ state: CircuitRaceFlag) {
            switch state {
            case .yellow, .doubleYellow: self = .yellow
            case .red: self = .red
            case .safetyCar: self = .safetyCar
            case .virtualSafetyCar: self = .virtualSafetyCar
            default: return nil
            }
        }

        var colour: Color {
            switch self {
            case .red: .red
            case .safetyCar: .orange
            case .yellow, .virtualSafetyCar: .yellow
            }
        }

        func title(zones: [History.FlagZone]) -> String? {
            switch self {
            case .safetyCar: return "SC"
            case .virtualSafetyCar: return "VSC"
            case .yellow:
                let sectors = zones.filter(\.timed)
                return sectors.isEmpty ? nil : sectors.map(\.title).joined(separator: "/")
            case .red: return nil
            }
        }
    }

    private struct Fade: Equatable {
        let from: Double
        let start: Date
    }

    private struct VerticalFade {
        let start: Date
        let mode: HomePositionChartMode
        let from: ClosedRange<Double>
    }

    private struct RankMorph {
        let start: Date
        let from: [DetailLevel: Double]
    }

    private struct ViewportGesture {
        var translation: CGFloat = 0
        var magnification: CGFloat = 1
        var anchor: CGFloat = 0.5
        var verticalDrag = 0.0
        var verticalAnchor = 0.5
    }

    private struct Skip {
        let date: Date
        let window: ClosedRange<Double>
        let frontier: Double
        let grid: Double
    }

    private struct Frame {
        let now: Date
        let window: ClosedRange<Double>
        let frontier: Double
        let grid: Double
        let labels: Double
    }

    private struct Plot {
        let rect: CGRect
        let window: ClosedRange<Double>
        let vertical: ClosedRange<Double>
        let detail: DetailLevel

        var detailInset: CGFloat {
            switch detail {
            case .lap: 0
            case .sector: 12
            case .miniSector: 22
            }
        }

        func x(_ value: Double) -> CGFloat {
            let fraction = (value - window.lowerBound) / (window.upperBound - window.lowerBound)
            return rect.minX + rect.width * CGFloat(fraction)
        }

        func y(_ value: Double) -> CGFloat {
            let fraction = (value - vertical.lowerBound) / (vertical.upperBound - vertical.lowerBound)
            return rect.minY + rect.height * CGFloat(fraction)
        }
    }

    private typealias RankVertex = Archive.PositionDetails.RankVertex
    private typealias RankPath = Archive.PositionDetails.RankPath

    private struct DriverEdgeLabel: Identifiable {
        let id: Int
        let code: String
        let index: Int
        var y: CGFloat
    }

    private struct LappingTrail: Identifiable {
        let id: Int
        let path: Path
        let badge: CGPoint?
    }

    private let leftGutter: CGFloat = 38
    private var rightGutter: CGFloat { mode == .position ? 28 : 49 }
    private let gridDuration: TimeInterval = 0.48
    private let dataDelay: TimeInterval = 0.70
    private let zoomOutDuration: TimeInterval = 0.40
    private let rankMorphDuration: TimeInterval = 0.28
    private var introWindowLength: Double { min(history.isQualifying ? 10 : 7, history.end) }
    private var revealDuration: TimeInterval {
        max(5, history.nominalEnd * 0.36) * history.playbackEnd / history.end
    }

    private var styles: [Int: HomeLapTimesChart.TeamStyle] {
        let series = history.traces.map { trace in
            Archive.LapTimeSeries(id: trace.id, driver: trace.driver, points: [])
        }
        return HomeLapTimesChart.teamStyles(for: series, standings: standings)
    }

    var body: some View {
        plotArea
            .onAppear(perform: startIntro)
            .onChange(of: ready) { _, _ in startRevealIfReady() }
            .task(id: intro) { await finishGrid() }
            .task(id: skip?.date ?? revealStart) { await finishIntro() }
            .task(id: pan?.startedAt) { await finishPan() }
            .task(id: fades) { await finishFades() }
            .task(id: rankMorph?.start) { await finishRankMorph() }
            .onDisappear { zoomed = false }
    }

    private var plotArea: some View {
        let animatingIntro = intro != nil && (!gridSettled || readyAt != nil)
        let paused = !animatingIntro && pan == nil && fades.isEmpty && rankMorph == nil
        let schedule: AnimationTimelineSchedule = .animation(minimumInterval: 1.0 / 60, paused: paused)
        let teamStyles = styles
        let bounds = verticalBounds(excluding: muted)
        return GeometryReader { viewport in
            SwiftUI.TimelineView(schedule) { timeline in
                let now: Date = paused ? .now : timeline.date
                let plotWidth = max(1, viewport.size.width - leftGutter - rightGutter)
                let frame = animationFrame(now: now, width: plotWidth)
                let size = CGSize(width: viewport.size.width, height: max(1, viewport.size.height - 28))
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Text("Positions en piste")
                            .font(.subheadline.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                            .fixedSize(horizontal: true, vertical: false)
                        sessionTimeline(window: frame.window, now: frame.now)
                            .padding(.trailing, 4)
                            .opacity(ready ? 1 : 0)
                            .allowsHitTesting(ready)
                            .accessibilityHidden(!ready)
                    }
                    .frame(height: 28)
                    chart(in: size, frame: frame, styles: teamStyles, bounds: bounds)
                }
            }
        }
        .accessibilityLabel(history.isQualifying ? "Évolution des positions en qualification" : "Évolution des positions en course")
    }

    private func chart(in size: CGSize, frame: Frame, styles: [Int: HomeLapTimesChart.TeamStyle],
                       bounds: ClosedRange<Double>) -> some View {
        let fullVertical = visibleVerticalBounds(bounds, at: frame.now)
        let vertical = timeViewport(in: fullVertical)
        let labelPitch: CGFloat = 12
        let ranks = history.traces.compactMap { $0.points.first?.rank }.map(Double.init)
        let above = mode == .position ? ranks.reduce(0.0) { $0 + unit(vertical.lowerBound - $1) } : 0
        let below = mode == .position ? ranks.reduce(0.0) { $0 + unit($1 - vertical.upperBound) } : 0
        let top = 10 + CGFloat(above) * labelPitch
        let normalGutter: CGFloat = history.isQualifying ? 35 : history.lappingGuides.isEmpty ? 23 : 31
        let showsFlagSpace = !ready || !history.flags.isEmpty
        let axisGutter: CGFloat = showsFlagSpace ? (history.isQualifying ? 53 : 42) : normalGutter
        let width = max(1, size.width - leftGutter - rightGutter)
        let detail = detailLevel(for: frame.window)
        let bottom = axisGutter + 22 + CGFloat(below) * labelPitch
        let rect = CGRect(x: leftGutter, y: top, width: width, height: max(1, size.height - bottom - top))
        let plot = Plot(rect: rect, window: frame.window, vertical: vertical, detail: detail)
        let guideTime = intro == nil ? history.playbackEnd : frame.frontier
        let trails = lappingTrails(plot: plot, frontier: guideTime)
        let rankPaths = displayedRankPaths(weights: rankWeights(at: frame.now))
        let followsWindow = plot.window.upperBound - plot.window.lowerBound < history.end - 1e-8
        return Canvas { context, _ in
            drawChart(in: context, plot: plot, frame: frame, styles: styles, trails: trails, rankPaths: rankPaths)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(SpatialTapGesture().onEnded { value in
            if rect.contains(value.location) { accelerate(frame) }
        })
        .simultaneousGesture(zoomGesture(size: size, rect: rect), including: intro == nil ? .all : .none)
        .overlay(alignment: .topLeading) {
            if followsWindow {
                driverEdgeButtons(right: false, plot: plot, frame: frame, styles: styles, rankPaths: rankPaths)
            } else {
                driverButtons(plot: plot, frame: frame, styles: styles, labelPitch: labelPitch)
            }
            if mode == .position {
                driverEdgeButtons(right: true, plot: plot, frame: frame, styles: styles, rankPaths: rankPaths)
            }
        }
        .overlay(alignment: .topLeading) {
            ForEach(trails) { trail in
                if let point = trail.badge {
                    lapBadge(trail.id).position(x: point.x, y: point.y)
                }
            }
            .allowsHitTesting(false)
        }
        .onChange(of: detail, initial: true) { _, level in changeRankResolution(to: level) }
    }

    private func sessionTimeline(window: ClosedRange<Double>, now: Date) -> some View {
        let raw = timelineDragWindow != nil || timelineCoasting ? pan?.position(at: now) ?? panStart : nil
        let ribbon = timelineWindow(for: window, rawStart: raw)
        return GeometryReader { geometry in
            let travel = max(1, geometry.size.width - 12)
            Canvas { context, size in
                drawSessionTicks(in: context, size: size, window: ribbon,
                                 selection: (window.lowerBound + window.upperBound) / 2)
            }
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0),
                                       .init(color: .white, location: 0.05),
                                       .init(color: .white, location: 0.95),
                                       .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard abs(value.translation.width) >= 2 || timelineDragWindow != nil else { return }
                    let start = timelineCoasting ? pan?.position(at: .now) ?? window.lowerBound : window.lowerBound
                    let length = window.upperBound - window.lowerBound
                    let origin = timelineDragWindow ?? (start...(start + length))
                    timelineDragWindow = origin
                    updateTimelineDrag(value, origin: origin, travel: travel, released: false)
                }
                .onEnded { value in
                    if let origin = timelineDragWindow {
                        updateTimelineDrag(value, origin: origin, travel: travel, released: true)
                    } else if abs(value.translation.width) < 2 {
                        let fraction = unit(Double((value.location.x - 6) / travel))
                        let coordinate = ribbon.lowerBound + fraction * (ribbon.upperBound - ribbon.lowerBound)
                        seek(to: coordinate, preserving: window)
                    }
                    timelineDragWindow = nil
                })
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(axisSpace)) } action: { timelineBounds = $0 }
        .accessibilityLabel("Frise de la session")
        .accessibilityValue(timelineAccessibilityValue(at: (window.lowerBound + window.upperBound) / 2))
        .accessibilityAdjustableAction { direction in
            let midpoint = (window.lowerBound + window.upperBound) / 2
            let step = max(0.25, min(1, (window.upperBound - window.lowerBound) / 3))
            switch direction {
            case .increment: seek(to: midpoint + step, preserving: window)
            case .decrement: seek(to: midpoint - step, preserving: window)
            @unknown default: break
            }
        }
    }

    private func timelineWindow(for graph: ClosedRange<Double>, rawStart: Double? = nil) -> ClosedRange<Double> {
        let graphLength = graph.upperBound - graph.lowerBound
        let length = min(history.end, max(5, sqrt(history.end * graphLength)))
        let limit = max(0, history.end - graphLength)
        let graphStart = min(limit, max(0, graph.lowerBound))
        let center = graphStart + graphLength / 2
        let normalStart = min(history.end - length, max(0, center - length / 2))
        let stretch: Double
        if let rawStart, !reduceMotion {
            let edge = min(limit, max(0, rawStart))
            stretch = PanMotion.resisted(rawStart - edge, length: length)
        } else {
            stretch = graph.lowerBound - graphStart
        }
        let start = normalStart + stretch
        return start...(start + length)
    }

    private func drawSessionTicks(in context: GraphicsContext, size: CGSize,
                                  window: ClosedRange<Double>, selection: Double) {
        let width = max(1, size.width - 12)
        let baseline = size.height - 7
        let span = window.upperBound - window.lowerBound
        func x(_ value: Double) -> CGFloat { 6 + width * CGFloat((value - window.lowerBound) / span) }
        let laps = (0...Int(history.nominalEnd)).map(Double.init)
        let major: [Double]
        let minor: [Double]
        if history.isQualifying {
            let finishes = (details?.reference ?? []).filter { $0.segment == nil && $0.sector == 3 }.map(\.x)
            major = finishes.isEmpty ? laps : [0] + finishes
            minor = zip(major, major.dropFirst()).flatMap { start, end -> [Double] in
                let length = end - start
                guard length > 0, length <= 3 else { return [] }
                return [start + length / 3, start + 2 * length / 3]
            }
        } else {
            major = laps
            minor = laps.dropLast().flatMap { [$0 + 1.0 / 3.0, $0 + 2.0 / 3.0] }
        }

        let center = x(selection)
        for position in minor where window.contains(position) {
            let at = x(position)
            stroke(from: CGPoint(x: at, y: baseline - 5), to: CGPoint(x: at, y: baseline),
                   in: context, colour: .white.opacity(0.32))
        }
        for position in major where window.contains(position) {
            let at = x(position)
            let opacity = 0.80 - 0.30 * min(1, abs(at - center) / max(1, width / 2))
            stroke(from: CGPoint(x: at, y: baseline - 12), to: CGPoint(x: at, y: baseline),
                   in: context, colour: .white.opacity(Double(opacity)))
        }
        stroke(from: CGPoint(x: center, y: baseline - 15), to: CGPoint(x: center, y: baseline + 3),
               in: context, colour: .white)
    }

    private func updateTimelineDrag(_ drag: DragGesture.Value, origin: ClosedRange<Double>,
                                    travel: CGFloat, released: Bool) {
        let length = timelineGraphLength(preserving: origin)
        let ribbon = timelineWindow(for: origin)
        let ribbonLength = ribbon.upperBound - ribbon.lowerBound
        let speed = min(18, ribbonLength)
        let midpoint = (origin.lowerBound + origin.upperBound) / 2
        let offset = Double(drag.translation.width / travel) * speed
        let raw = midpoint - length / 2 - offset
        if released {
            timelineHapticLap = nil
        } else if !history.isQualifying {
            let center = min(history.end - length / 2, max(length / 2, raw + length / 2))
            let lap = Int(center.rounded(.down))
            if let previous = timelineHapticLap, previous != lap { HomeHaptics.tick() }
            timelineHapticLap = lap
        }
        setTimelineZoom(length)
        if released {
            let velocity = Double((drag.predictedEndTranslation.width - drag.translation.width) / travel)
            settleHorizontalPan(raw: raw, length: length, velocity: velocity, projectionLength: speed,
                                timelineElasticLength: ribbonLength)
            timelineCoasting = pan != nil
        } else {
            timelineCoasting = false
            panStart = raw
            pan = nil
        }
    }

    private func seek(to value: Double, preserving window: ClosedRange<Double>) {
        HomeHaptics.selection()
        let length = timelineGraphLength(preserving: window)
        setTimelineZoom(length)
        panStart = min(history.end - length, max(0, value - length / 2))
        pan = nil
        timelineCoasting = false
    }

    private func timelineGraphLength(preserving window: ClosedRange<Double>) -> Double {
        let length = window.upperBound - window.lowerBound
        return length >= history.end - 1e-8 ? introWindowLength : length
    }

    private func setTimelineZoom(_ length: Double) {
        zoomFactor = history.end / length
        zoomed = zoomFactor > 1
        if intro != nil {
            hasPlayed = true
            intro = nil
            skip = nil
        }
    }

    private func timelineAccessibilityValue(at value: Double) -> String {
        if history.isQualifying { return "\(Int(value)) min" }
        return "Tour \(min(Int(history.nominalEnd), Int(value) + 1))"
    }

    private func detailLevel(for window: ClosedRange<Double>) -> DetailLevel {
        guard details != nil else { return .lap }
        let span = window.upperBound - window.lowerBound
        if span <= 0.70 { return .miniSector }
        if span <= 2.75 { return .sector }
        return .lap
    }

    private func changeRankResolution(to level: DetailLevel) {
        guard rankResolution != level else { return }
        let now = Date.now
        let current = rankWeights(at: now)
        rankResolution = level
        rankMorph = reduceMotion ? nil : RankMorph(start: now, from: current)
    }

    private func rankWeights(at now: Date) -> [DetailLevel: Double] {
        guard let morph = rankMorph else { return [rankResolution: 1] }
        let t = unit(now.timeIntervalSince(morph.start) / rankMorphDuration)
        let progress = t * t * (3 - 2 * t)
        var result = morph.from.mapValues { $0 * (1 - progress) }
        result[rankResolution, default: 0] += progress
        return result
    }

    private func finishRankMorph() async {
        guard let morph = rankMorph else { return }
        let duration = max(0, morph.start.addingTimeInterval(rankMorphDuration).timeIntervalSinceNow)
        do { try await Task.sleep(for: .seconds(duration)) }
        catch { return }
        guard !Task.isCancelled, rankMorph?.start == morph.start else { return }
        rankMorph = nil
    }

    private func verticalBounds(excluding hidden: Set<Int>) -> ClosedRange<Double> {
        let visible = history.traces.filter { !hidden.contains($0.id) }
        let traces = visible.isEmpty ? history.traces : visible
        var low = Double.infinity
        var high = -Double.infinity
        for trace in traces {
            let points = mode == .position ? trace.points : trace.timePoints
            for point in points {
                guard let value = mode.value(of: point) else { continue }
                low = min(low, value)
                high = max(high, value)
            }
        }
        guard low.isFinite, high.isFinite else {
            return !ready && mode == .position ? 1...Double(history.lastRank) : 0...1
        }
        if low == high {
            let padding = mode == .position ? 0.5 : 0.25
            return max(mode == .position ? 1 : 0, low - padding)...(high + padding)
        }
        return low...high
    }

    private func visibleVerticalBounds(_ target: ClosedRange<Double>, at now: Date) -> ClosedRange<Double> {
        guard let fade = verticalFade, fade.mode == mode else { return target }
        let t = unit(now.timeIntervalSince(fade.start) / 0.26)
        let ease = t * t * (3 - 2 * t)
        let lower = fade.from.lowerBound + (target.lowerBound - fade.from.lowerBound) * ease
        let upper = fade.from.upperBound + (target.upperBound - fade.from.upperBound) * ease
        return lower...upper
    }

    private func timeViewport(in bounds: ClosedRange<Double>) -> ClosedRange<Double> {
        guard mode == .time else { return bounds }
        let viewport = zoomedVerticalWindow(drag: gesture.verticalDrag, anchor: gesture.verticalAnchor)
        let span = bounds.upperBound - bounds.lowerBound
        let lower = bounds.lowerBound + span * viewport.lowerBound
        let upper = bounds.lowerBound + span * viewport.upperBound
        return lower...upper
    }

    private func zoomedVerticalWindow(drag: Double, anchor: Double) -> ClosedRange<Double> {
        let width = verticalWindow.upperBound - verticalWindow.lowerBound
        let newWidth = min(1, max(1.0 / 12, width * exp(-2.5 * drag)))
        let fixed = verticalWindow.lowerBound + width * anchor
        let start = min(1 - newWidth, max(0, fixed - newWidth * anchor))
        return start...(start + newWidth)
    }

    private var revealStart: Date? {
        guard let intro, let readyAt else { return nil }
        return max(readyAt, intro.addingTimeInterval(dataDelay))
    }

    private func startIntro() {
        guard !hasPlayed else { return }
        hasPlayed = true
        guard !reduceMotion else { return }
        intro = .now
        startRevealIfReady()
    }

    private func startRevealIfReady() {
        guard ready, intro != nil, readyAt == nil else { return }
        readyAt = .now
        zoomed = history.end > introWindowLength
    }

    private func finishGrid() async {
        guard let intro else { return }
        let wait = max(0, intro.addingTimeInterval(gridDuration).timeIntervalSinceNow)
        do { try await Task.sleep(for: .seconds(wait)) }
        catch { return }
        if !Task.isCancelled { gridSettled = true }
    }

    private func animationFrame(now: Date, width: CGFloat) -> Frame {
        guard let intro else {
            let progress: Double = hasPlayed || reduceMotion ? 1 : 0
            let frontier = ready && progress > 0 ? history.end : -1
            return Frame(now: now, window: manualWindow(now: now, width: width),
                         frontier: frontier, grid: progress, labels: progress)
        }
        let grid = unit(now.timeIntervalSince(intro) / gridDuration)
        let length = introWindowLength
        guard let revealStart, let readyAt else {
            return Frame(now: now, window: 0...length, frontier: -1, grid: grid, labels: 0)
        }
        let labels = unit(now.timeIntervalSince(readyAt) / gridDuration)
        if let skip {
            let progress = unit(now.timeIntervalSince(skip.date) / zoomOutDuration)
            let ease = 1 - pow(1 - progress, 3)
            let first = skip.window.lowerBound * (1 - ease)
            let last = skip.window.upperBound + (history.end - skip.window.upperBound) * ease
            let frontier = skip.frontier + (history.playbackEnd - skip.frontier) * ease
            return Frame(now: now, window: first...last, frontier: frontier,
                         grid: skip.grid + (1 - skip.grid) * ease, labels: max(labels, ease))
        }
        let elapsed = now.timeIntervalSince(revealStart)
        let progress = unit(elapsed / revealDuration)
        let frontier = elapsed < 0 ? -1 : history.playbackEnd * progress
        let start = min(history.end - length, max(0, frontier - length * 0.8))
        let settle = unit((elapsed - revealDuration) / zoomOutDuration)
        let ease = settle * settle * (3 - 2 * settle)
        let first = start * (1 - ease)
        let last = start + length + (history.end - start - length) * ease
        return Frame(now: now, window: first...last, frontier: frontier, grid: grid, labels: labels)
    }

    private func accelerate(_ frame: Frame) {
        guard revealStart != nil, skip == nil else { return }
        HomeHaptics.selection()
        skip = Skip(date: .now, window: frame.window, frontier: frame.frontier, grid: frame.grid)
    }

    private func finishIntro() async {
        guard let revealStart else { return }
        let end = skip?.date.addingTimeInterval(zoomOutDuration)
            ?? revealStart.addingTimeInterval(revealDuration + zoomOutDuration)
        do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) }
        catch { return }
        guard !Task.isCancelled else { return }
        self.intro = nil
        skip = nil
        zoomed = false
    }

    private func displayedRankPaths(weights: [DetailLevel: Double]) -> [Int: RankPath] {
        guard mode == .position else { return [:] }
        return Dictionary(uniqueKeysWithValues: history.traces.compactMap { trace in
            displayedRankPath(for: trace.id, weights: weights).map { (trace.id, $0) }
        })
    }

    private func driverEdgeButtons(right: Bool, plot: Plot, frame: Frame, styles: [Int: HomeLapTimesChart.TeamStyle],
                                   rankPaths: [Int: RankPath]) -> some View {
        let labels = driverEdgeLabels(right: right, plot: plot, frame: frame, rankPaths: rankPaths)
        let width = right ? rightGutter - 3 : leftGutter - 10
        let x = right ? plot.rect.maxX + rightGutter / 2 : width / 2
        let rowHeight = plot.rect.height / CGFloat(max(1, history.traces.count - 1))
        return ForEach(labels) { driver in
            driverButton(driver, x: x, width: width, rowHeight: rowHeight, frame: frame,
                         style: styles[driver.id], right: right)
        }
    }

    private func driverEdgeLabels(right: Bool, plot: Plot, frame: Frame,
                                  rankPaths: [Int: RankPath]) -> [DriverEdgeLabel] {
        let edge = right ? plot.window.upperBound : plot.window.lowerBound
        let x = min(history.end, max(0, edge))
        var labels = history.traces.enumerated().compactMap { index, trace -> DriverEdgeLabel? in
            let path = rankPaths[trace.id]
            let points = mode == .position ? trace.points : trace.timePoints
            guard let last = points.last, x >= (path?.start ?? points.first?.x ?? 0) else { return nil }
            let end = path?.end ?? last.x
            if intro != nil {
                let visibleEnd = history.isQualifying ? frame.frontier : raceTraceEnd(trace.racePlayback, at: frame.frontier)
                guard x <= visibleEnd || (!right && x == 0) else { return nil }
            }
            if x > end {
                // Keep the classified finish order at the right edge after
                // the cars cross the line at slightly different times.
                let finished = history.isQualifying
                    ? x >= history.end - 1e-8
                    : (trace.points.last?.x ?? 0) >= history.nominalEnd - 1e-8
                guard right, intro == nil, finished else { return nil }
            }
            let sample = min(x, end)
            let value = rankValue(at: sample, vertices: path?.vertices ?? []) ?? detailValue(at: sample, points: points)
            guard let value else { return nil }
            if right && !plot.vertical.contains(value) { return nil }
            let y = min(plot.rect.maxY, max(plot.rect.minY, plot.y(value)))
            return DriverEdgeLabel(id: trace.id, code: trace.code, index: index, y: y)
        }.sorted { ($0.y, $0.index) < ($1.y, $1.index) }

        // Separate names briefly when two traces meet at an edge, without
        // changing which name is above the other after the crossing.
        let spacing = min(10, plot.rect.height / CGFloat(max(1, labels.count - 1)))
        for index in labels.indices.dropFirst() {
            labels[index].y = max(labels[index].y, labels[index - 1].y + spacing)
        }
        if let last = labels.indices.last, labels[last].y > plot.rect.maxY {
            labels[last].y = plot.rect.maxY
            for index in labels.indices.dropLast().reversed() {
                labels[index].y = min(labels[index].y, labels[index + 1].y - spacing)
            }
        }
        return labels
    }

    private func driverButtons(plot: Plot, frame: Frame, styles: [Int: HomeLapTimesChart.TeamStyle],
                               labelPitch: CGFloat) -> some View {
        let ranks = history.traces.compactMap { $0.points.first?.rank }.map(Double.init)
        return ForEach(Array(history.traces.enumerated()), id: \.element.id) { index, trace in
            if let rank = trace.points.first?.rank {
                let rowHeight = plot.rect.height / CGFloat(max(1, ranks.count - 1))
                let y = driverLabelY(index: index, value: Double(rank), plot: plot, ranks: ranks,
                                     rowHeight: rowHeight, labelPitch: labelPitch)
                let driver = DriverEdgeLabel(id: trace.id, code: trace.code, index: index, y: y)
                let width = leftGutter - 10
                driverButton(driver, x: width / 2, width: width, rowHeight: rowHeight,
                             frame: frame, style: styles[trace.id], right: false)
            }
        }
    }

    private func driverButton(_ driver: DriverEdgeLabel, x: CGFloat, width: CGFloat, rowHeight: CGFloat,
                              frame: Frame, style: HomeLapTimesChart.TeamStyle?, right: Bool) -> some View {
        let delay = Double(driver.index) * 0.014
        let progress = unit((frame.labels - delay - 0.10) / 0.50)
        let damping = exp(-5.8 * progress)
        let oscillation = cos(9 * progress)
        let scale = CGFloat(progress == 1 ? 1 : max(0.08, 1 - damping * oscillation))
        return Button { toggle(driver.id) } label: {
            Text(driver.code)
                .font(.system(size: min(11, rowHeight * 0.8), weight: .semibold, design: .monospaced))
                .foregroundStyle(style?.colour ?? .gray)
                .frame(width: width, height: min(rowHeight, 12))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .scaleEffect(scale, anchor: right ? .trailing : .leading)
        .opacity(progress * opacity(driver.id, at: frame.now))
        .position(x: x, y: driver.y)
        .allowsHitTesting(progress > 0.5)
        .accessibilityLabel(right ? "\(driver.code), à droite" : driver.code)
        .accessibilityValue(muted.contains(driver.id) ? "Atténué" : "Visible")
    }

    private func driverLabelY(index: Int, value: Double, plot: Plot, ranks: [Double],
                              rowHeight: CGFloat, labelPitch: CGFloat) -> CGFloat {
        if mode == .time { return plot.rect.minY + CGFloat(index) * rowHeight }
        if value < plot.vertical.lowerBound {
            let rows = ranks.filter { $0 >= value }.reduce(0.0) { $0 + unit(plot.vertical.lowerBound - $1) }
            return plot.rect.minY - CGFloat(rows) * labelPitch
        }
        if value > plot.vertical.upperBound {
            let rows = ranks.filter { $0 <= value }.reduce(0.0) { $0 + unit($1 - plot.vertical.upperBound) }
            return plot.rect.maxY + CGFloat(rows) * labelPitch
        }
        return plot.y(value)
    }

    private func toggle(_ id: Int) {
        HomeHaptics.selection()
        let now = Date.now
        if !reduceMotion {
            fades[id] = Fade(from: opacity(id, at: now), start: now)
            let bounds = visibleVerticalBounds(verticalBounds(excluding: muted), at: now)
            verticalFade = VerticalFade(start: now, mode: mode, from: bounds)
        }
        if muted.contains(id) { muted.remove(id) }
        else { muted.insert(id) }
    }

    private func opacity(_ id: Int, at now: Date) -> Double {
        let target = muted.contains(id) ? 0.25 : 1
        guard let fade = fades[id], !reduceMotion else { return target }
        let t = unit(now.timeIntervalSince(fade.start) / 0.26)
        return fade.from + (target - fade.from) * t * t * (3 - 2 * t)
    }

    private func finishFades() async {
        guard let latest = fades.values.map(\.start).max() else { return }
        do { try await Task.sleep(for: .seconds(max(0, latest.addingTimeInterval(0.26).timeIntervalSinceNow))) }
        catch { return }
        if !Task.isCancelled {
            fades = [:]
            verticalFade = nil
        }
    }

    private func manualWindow(now: Date, width: CGFloat) -> ClosedRange<Double> {
        let length = history.end / boundedZoom(gesture.magnification)
        let raw = rawStart(gesture, width: width, origin: pan?.position(at: now) ?? panStart)
        let edge = min(history.end - length, max(0, raw))
        let first = edge + (reduceMotion ? 0 : PanMotion.resisted(raw - edge, length: length))
        return first...(first + length)
    }

    private func boundedZoom(_ magnification: CGFloat) -> Double {
        let limit = max(1, history.end / 0.16)
        return min(limit, max(1, zoomFactor * Double(magnification)))
    }

    private func rawStart(_ value: ViewportGesture, width: CGFloat, origin: Double) -> Double {
        let before = history.end / zoomFactor
        let after = history.end / boundedZoom(value.magnification)
        return origin + (before - after) * Double(value.anchor) - Double(value.translation / width) * after
    }

    private func zoomGesture(size: CGSize, rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 8).simultaneously(with: MagnifyGesture())
            .updating($gesture) { value, state, _ in
                let drag = value.second == nil ? chartDrag(value.first, in: rect) : nil
                state.translation = drag?.translation.width ?? 0
                state.magnification = value.second?.magnification ?? 1
                let anchor = (value.second?.startAnchor.x ?? 0.5) * size.width
                state.anchor = CGFloat(unit(Double((anchor - rect.minX) / rect.width)))
                if value.second == nil, let vertical = verticalDrag(value.first, in: rect) {
                    state.verticalDrag = vertical.distance
                    state.verticalAnchor = vertical.anchor
                } else {
                    state.verticalDrag = 0
                }
            }
            .onChanged { value in
                guard chartDrag(value.first, in: rect) != nil || value.second != nil, let pan else { return }
                panStart = pan.position(at: .now)
                self.pan = nil
                timelineCoasting = false
            }
            .onEnded { value in
                if value.second == nil, let vertical = verticalDrag(value.first, in: rect) {
                    verticalWindow = zoomedVerticalWindow(drag: vertical.distance, anchor: vertical.anchor)
                    return
                }
                let drag = value.second == nil ? chartDrag(value.first, in: rect) : nil
                guard drag != nil || value.second != nil else { return }
                let anchor = (value.second?.startAnchor.x ?? 0.5) * size.width
                let relative = CGFloat(unit(Double((anchor - rect.minX) / rect.width)))
                let final = ViewportGesture(translation: drag?.translation.width ?? 0,
                                            magnification: value.second?.magnification ?? 1, anchor: relative)
                let velocity = drag.map { Double(($0.predictedEndTranslation.width - $0.translation.width) / rect.width) }
                settlePan(final, width: rect.width, velocity: velocity)
            }
    }

    private func chartDrag(_ drag: DragGesture.Value?, in rect: CGRect) -> DragGesture.Value? {
        guard zoomed, let drag, rect.contains(drag.startLocation),
              abs(drag.translation.width) >= abs(drag.translation.height) else { return nil }
        return drag
    }

    private func verticalDrag(_ drag: DragGesture.Value?, in rect: CGRect) -> (distance: Double, anchor: Double)? {
        guard mode == .time, let drag, rect.contains(drag.startLocation),
              abs(drag.translation.height) > abs(drag.translation.width) else { return nil }
        let distance = Double(drag.translation.height / rect.height)
        let anchor = unit(Double((drag.startLocation.y - rect.minY) / rect.height))
        return (distance, anchor)
    }

    private func settlePan(_ gesture: ViewportGesture, width: CGFloat, velocity: Double?) {
        timelineCoasting = false
        let raw = rawStart(gesture, width: width, origin: panStart)
        let factor = boundedZoom(gesture.magnification)
        zoomFactor = factor > 1.015 ? factor : 1
        zoomed = zoomFactor > 1
        let length = history.end / zoomFactor
        settleHorizontalPan(raw: raw, length: length, velocity: velocity, projectionLength: length)
    }

    private func settleHorizontalPan(raw: Double, length: Double, velocity: Double?, projectionLength: Double,
                                     timelineElasticLength: Double? = nil) {
        let limit = history.end - length
        let edge = min(limit, max(0, raw))
        guard let velocity, zoomed, !reduceMotion else {
            panStart = edge
            pan = nil
            return
        }
        if raw != edge {
            let duration = timelineElasticLength == nil ? 0.30 : 0.36
            pan = PanMotion(startedAt: .now, start: raw, end: edge, duration: duration,
                            elasticLength: timelineElasticLength ?? length)
        } else {
            let projected = raw - min(1.75, max(-1.75, velocity)) * projectionLength
            let target = min(limit, max(0, projected))
            let distance = abs(target - raw)
            if distance >= length * 0.004 {
                let duration = max(0.10, 0.45 * distance / abs(projected - raw))
                pan = PanMotion(startedAt: .now, start: raw, end: target, duration: duration)
            } else {
                pan = nil
            }
        }
        panStart = raw
    }

    private func finishPan() async {
        guard let motion = pan else { return }
        let remaining = motion.startedAt.addingTimeInterval(motion.duration).timeIntervalSinceNow
        do { try await Task.sleep(for: .seconds(max(0, remaining))) }
        catch { return }
        guard !Task.isCancelled, pan?.startedAt == motion.startedAt else { return }
        panStart = motion.end
        pan = nil
        timelineCoasting = false
    }

    private func drawChart(in context: GraphicsContext, plot: Plot, frame: Frame,
                           styles: [Int: HomeLapTimesChart.TeamStyle], trails: [LappingTrail],
                           rankPaths: [Int: RankPath]) {
        drawFlags(in: context, plot: plot, frontier: frame.frontier)
        drawGrid(in: context, plot: plot, frame: frame)
        drawFlagTimeline(in: context, plot: plot, frontier: frame.frontier)
        let bounds = CGRect(x: plot.rect.minX, y: plot.rect.minY, width: plot.rect.width,
                            height: plot.rect.height + 14)
        var guides = context
        guides.clip(to: Path(bounds))
        for trail in trails {
            guard let center = trail.badge else { continue }
            let size = lappingBadgeSize(trail.id)
            let rect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                              width: size.width, height: size.height)
            let clearance: CGFloat = 1
            var mask = Path(bounds.insetBy(dx: -size.width, dy: -size.height))
            mask.addPath(Path(roundedRect: rect.insetBy(dx: -clearance, dy: -clearance),
                              cornerRadius: size.height / 2 + clearance))
            guides.clip(to: mask, style: FillStyle(eoFill: true))
        }
        for trail in trails {
            guides.stroke(trail.path, with: .color(.black.opacity(0.60)),
                          style: StrokeStyle(lineWidth: 3, lineCap: .round))
            guides.stroke(trail.path, with: .color(lappingColour(trail.id)),
                          style: StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: [4, 3]))
        }
        var clipped = context
        clipped.clip(to: Path(plot.rect.insetBy(dx: -8, dy: -8)))
        for isMuted in [true, false] {
            for trace in history.traces where muted.contains(trace.id) == isMuted {
                var layer = clipped
                layer.opacity = opacity(trace.id, at: frame.now)
                drawTrace(trace, in: layer, plot: plot, frontier: frame.frontier,
                          showHead: intro != nil, style: styles[trace.id], rankPath: rankPaths[trace.id])
            }
        }
    }

    private func lappingTrails(plot: Plot, frontier: Double) -> [LappingTrail] {
        history.lappingGuides.compactMap { guide in
            guard let first = guide.crossings.first, !guide.boundary.isEmpty else { return nil }
            let end = min(history.playbackEnd, frontier)
            let value = lappingValue(guide.boundary, at: first.x)
            let entry = CGPoint(x: plot.x(first.x), y: plot.y(value))
            var path = Path()
            var tip: CGPoint
            if mode == .position {
                // Project backward from the first pass at exactly one place
                // per lap, down to the bottom of the full starting field.
                let leadIn = min(first.x, max(0, Double(history.lastRank) + 0.5 - value))
                let startTime = first.time - leadIn
                guard end >= startTime else { return nil }
                let remaining = max(0, first.time - end)
                path.move(to: CGPoint(x: plot.x(first.x - leadIn), y: plot.y(value + leadIn)))
                tip = CGPoint(x: plot.x(first.x - remaining), y: plot.y(value + remaining))
                path.addLine(to: tip)
            } else {
                guard end >= first.approachTime else { return nil }
                let entryStart = min(first.approachX, max(0, first.x - 1.2))
                let origin = CGPoint(x: plot.x(entryStart), y: plot.rect.maxY + 13)
                let duration = first.time - first.approachTime
                let progress = duration > 0 ? unit((end - first.approachTime) / duration) : 1
                let portion = CGFloat(0.20 + 0.80 * progress)
                let control = CGPoint(x: origin.x, y: origin.y + (entry.y - origin.y) * portion)
                tip = CGPoint(x: origin.x + (entry.x - origin.x) * portion * portion,
                              y: control.y + (entry.y - control.y) * portion)
                path.move(to: origin)
                path.addQuadCurve(to: tip, control: control)
            }
            if end >= first.time {
                let headX = lappingX(guide, at: end)
                for sample in guide.boundary where sample.x > first.x && sample.x < headX {
                    path.addLine(to: CGPoint(x: plot.x(sample.x), y: plot.y(lappingValue(sample))))
                }
                let value = lappingValue(guide.boundary, at: headX)
                tip = CGPoint(x: plot.x(headX), y: plot.y(value))
                path.addLine(to: tip)
            }
            let atLegend = intro == nil && mode == .position
            let x = atLegend ? plot.rect.maxX + 4 : min(plot.rect.maxX, max(plot.rect.minX, tip.x))
            let visibleY = tip.y >= plot.rect.minY && tip.y <= plot.rect.maxY + 13
            let badge = visibleY ? CGPoint(x: x, y: tip.y) : nil
            return LappingTrail(id: guide.laps, path: path, badge: badge)
        }
    }

    private func lappingX(_ guide: History.LappingGuide, at time: Double) -> Double {
        let crossings = guide.crossings
        let index = crossings.firstIndex { $0.time >= time } ?? crossings.count
        if index == 0 { return crossings[0].x }
        let a = crossings[index - 1]
        let b = index < crossings.count ? crossings[index].x : history.end
        let end = index < crossings.count ? crossings[index].time : history.playbackEnd
        let progress = end > a.time ? unit((time - a.time) / (end - a.time)) : 1
        return a.x + (b - a.x) * progress
    }

    private func lappingValue(_ sample: History.LappingGuide.Boundary) -> Double {
        mode == .position ? sample.rank : sample.gap
    }

    private func lappingValue(_ samples: [History.LappingGuide.Boundary], at x: Double) -> Double {
        guard let index = samples.firstIndex(where: { $0.x >= x }) else {
            return samples.last.map { lappingValue($0) } ?? 0
        }
        let b = samples[index]
        guard index > 0 else { return lappingValue(b) }
        let a = samples[index - 1]
        let progress = unit((x - a.x) / (b.x - a.x))
        return lappingValue(a) + (lappingValue(b) - lappingValue(a)) * progress
    }

    private func lappingColour(_ laps: Int) -> Color {
        Color(white: 0.43 + 0.47 * pow(0.62, Double(laps - 1)))
    }

    private func lappingBadgeTitle(_ laps: Int) -> String {
        laps == 1 ? "1 lap" : "\(laps) laps"
    }

    private func lappingBadgeSize(_ laps: Int) -> CGSize {
        CGSize(width: CGFloat(lappingBadgeTitle(laps).count) * 4 + 7, height: 11)
    }

    private func lapBadge(_ laps: Int) -> some View {
        let size = lappingBadgeSize(laps)
        return Text(verbatim: lappingBadgeTitle(laps))
            .font(.system(size: 6.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white)
            .lineLimit(1)
            .frame(width: size.width, height: size.height)
            .modifier(HomeGlass(radius: size.height / 2, clear: true))
            .overlay { Capsule().strokeBorder(lappingColour(laps), lineWidth: 0.7) }
    }

    private func occupiedRanks(at frontier: Double) -> Set<Int> {
        Set(history.traces.compactMap { trace in
            guard let finish = trace.points.last else { return nil }
            let finished = finish.x >= history.nominalEnd - 1e-8
            let onTrack = intro != nil && (trace.racePlayback.last?.time ?? 0) >= frontier
            guard finished || onTrack else { return nil }
            let position = intro == nil ? finish.x : raceTraceEnd(trace.racePlayback, at: frontier)
            return trace.points.last { $0.x <= position }?.rank ?? trace.points.first?.rank
        })
    }

    private func drawGrid(in context: GraphicsContext, plot: Plot, frame: Frame) {
        let rect = plot.rect
        let progress = frame.grid
        let ranks = ready && mode == .position && !history.isQualifying ? occupiedRanks(at: frame.frontier) : nil
        for tick in verticalTicks(plot.vertical, occupied: ranks) {
            let y = plot.y(tick.value)
            let fraction = Double((y - rect.minY) / rect.height)
            let local = unit(progress * 1.55 - fraction * 0.55)
            guard local > 0 else { continue }
            stroke(from: CGPoint(x: rect.minX, y: y), to: CGPoint(x: rect.minX + rect.width * CGFloat(local), y: y),
                   in: context, colour: .white.opacity(0.13 * local))
            if ready && mode == .time {
                label(tick.label, in: context, at: CGPoint(x: rect.maxX + rightGutter - 2, y: y),
                      anchor: .trailing, opacity: local * frame.labels)
            }
        }
        let width = plot.window.upperBound - plot.window.lowerBound
        let keepsBoundaryLaps = !history.isQualifying && width <= 2.75
        let interval = width <= 12 ? 1 : width <= 30 ? 5 : 10
        let first = max(0, Int(ceil(plot.window.lowerBound / Double(interval))) * interval)
        let last = Int(min(history.end, plot.window.upperBound))
        if first <= last {
            for tick in stride(from: first, through: last, by: interval) {
                let x = plot.x(Double(tick))
                let fraction = Double((x - rect.minX) / rect.width)
                let local = unit(progress * 1.55 - fraction * 0.55)
                guard local > 0 else { continue }
                stroke(from: CGPoint(x: x, y: rect.maxY),
                       to: CGPoint(x: x, y: rect.maxY - rect.height * CGFloat(local)),
                       in: context, colour: .white.opacity(0.11 * local))
                let interior = x - rect.minX > 24 && rect.maxX - x > 24
                if !keepsBoundaryLaps || interior {
                    label(history.isQualifying ? "\(tick)′" : String(tick), in: context,
                          at: CGPoint(x: x, y: rect.maxY + 11), opacity: local)
                }
            }
        }
        if keepsBoundaryLaps {
            drawBoundingLaps(in: context, plot: plot, opacity: progress)
        }
        drawSplitTicks(in: context, plot: plot, progress: progress)
        for phase in history.phases {
            let start = max(phase.start, plot.window.lowerBound)
            let end = min(phase.end, plot.window.upperBound)
            guard end > start else { continue }
            let y = rect.maxY + 25 + plot.detailInset
            stroke(from: CGPoint(x: plot.x(start), y: y), to: CGPoint(x: plot.x(end), y: y),
                   in: context, colour: .white.opacity(0.24 * progress))
            label(phase.title, in: context, at: CGPoint(x: plot.x((start + end) / 2), y: y - 4), opacity: progress)
            for edge in [phase.start, phase.end] where plot.window.contains(edge) {
                let x = plot.x(edge)
                stroke(from: CGPoint(x: x, y: rect.maxY),
                       to: CGPoint(x: x, y: rect.maxY - rect.height * CGFloat(progress)),
                       in: context, colour: .white.opacity(0.32 * progress), dash: [3, 3])
            }
        }
    }

    private func drawBoundingLaps(in context: GraphicsContext, plot: Plot, opacity: Double) {
        let maximum = max(1, Int(history.nominalEnd))
        let first = min(maximum - 1, max(0, Int(floor(plot.window.lowerBound))))
        let last = max(first + 1, min(maximum, Int(ceil(plot.window.upperBound))))
        let edgeWidth: CGFloat = 24
        let y = plot.rect.maxY + 11
        let left = plot.rect.minX
        let right = plot.rect.maxX

        var leftLayer = context
        leftLayer.clip(to: Path(CGRect(x: left, y: y - 7, width: edgeWidth + 14, height: 14)))
        let leftDistance = max(0, plot.x(Double(first + 1)) - left)
        if leftDistance < edgeWidth && first + 1 < maximum {
            label(String(first), in: leftLayer, at: CGPoint(x: left + leftDistance - edgeWidth, y: y),
                  anchor: .leading, opacity: opacity)
            label(String(first + 1), in: leftLayer, at: CGPoint(x: left + leftDistance, y: y),
                  anchor: .leading, opacity: opacity)
        } else {
            label(String(first), in: leftLayer, at: CGPoint(x: left, y: y), anchor: .leading, opacity: opacity)
        }

        var rightLayer = context
        rightLayer.clip(to: Path(CGRect(x: right - edgeWidth - 14, y: y - 7, width: edgeWidth + 14, height: 14)))
        let rightDistance = max(0, right - plot.x(Double(last - 1)))
        if rightDistance < edgeWidth && last - 1 > 0 {
            label(String(last), in: rightLayer, at: CGPoint(x: right + edgeWidth - rightDistance, y: y),
                  anchor: .trailing, opacity: opacity)
            label(String(last - 1), in: rightLayer, at: CGPoint(x: right - rightDistance, y: y),
                  anchor: .trailing, opacity: opacity)
        } else {
            label(String(last), in: rightLayer, at: CGPoint(x: right, y: y), anchor: .trailing, opacity: opacity)
        }
    }

    private func visibleSplits(_ splits: [Archive.PositionDetails.Split], in window: ClosedRange<Double>)
    -> ArraySlice<Archive.PositionDetails.Split> {
        var low = 0
        var high = splits.count
        while low < high {
            let middle = (low + high) / 2
            if splits[middle].x < window.lowerBound { low = middle + 1 }
            else { high = middle }
        }
        let start = low
        while low < splits.count && splits[low].x <= window.upperBound { low += 1 }
        return splits[start..<low]
    }

    private func drawSplitTicks(in context: GraphicsContext, plot: Plot, progress: Double) {
        guard plot.detail != .lap, let details else { return }
        let ticks = visibleSplits(details.reference, in: plot.window)
            .filter { $0.segment == nil || plot.detail == .miniSector }
        let span = plot.window.upperBound - plot.window.lowerBound
        let scale = Double(plot.rect.width) / span
        let labels = scale >= details.miniLabels.all.minimumScale ? details.miniLabels.all : details.miniLabels.even
        for tick in ticks {
            let x = plot.x(tick.x)
            let minor = tick.segment != nil
            let bottom = plot.rect.maxY
            let tickHeight: CGFloat = minor ? 2.5 : 5
            let colour = Color.white.opacity((minor ? 0.14 : 0.27) * progress)
            stroke(from: CGPoint(x: x, y: bottom + tickHeight),
                   to: CGPoint(x: x, y: plot.rect.minY), in: context, colour: colour)
            if !minor {
                label("S\(tick.sector)", in: context, at: CGPoint(x: x, y: bottom + 22),
                      colour: .white.opacity(0.7), size: 8, opacity: progress)
            }
        }
        if plot.detail == .miniSector && scale >= labels.minimumScale {
            for tick in labels.ticks where plot.window.contains(tick.x) {
                label(tick.title, in: context, at: CGPoint(x: plot.x(tick.x), y: plot.rect.maxY + 31),
                      size: 7, opacity: progress)
            }
        }
    }

    private func verticalTicks(_ bounds: ClosedRange<Double>, occupied: Set<Int>?) -> [(value: Double, label: String)] {
        if mode == .position {
            let first = Int(ceil(bounds.lowerBound))
            let last = Int(floor(bounds.upperBound))
            guard first <= last else { return [] }
            if let occupied {
                return occupied.sorted().filter { (first...last).contains($0) }.map { (Double($0), "P\($0)") }
            }
            let step = last - first > 11 ? 2 : 1
            var values = Array(stride(from: first, through: last, by: step))
            if values.last != last { values.append(last) }
            return values.map { (Double($0), "P\($0)") }
        }
        let span = bounds.upperBound - bounds.lowerBound
        let ideal = span / 6
        let magnitude = pow(10, floor(log10(ideal)))
        let step = ([1.0, 2, 5, 10].first { $0 * magnitude >= ideal } ?? 10) * magnitude
        let first = Int(ceil(bounds.lowerBound / step))
        let last = Int(floor(bounds.upperBound / step))
        guard first <= last else { return [] }
        let decimals = min(3, max(0, Int(ceil(-log10(step)))))
        return (first...last).map { index in
            let seconds = Double(index) * step
            return (seconds, String(format: "%.*f s", decimals, seconds))
        }
    }

    private func drawTrace(_ trace: History.Trace, in context: GraphicsContext, plot: Plot,
                           frontier: Double, showHead: Bool, style: HomeLapTimesChart.TeamStyle?, rankPath: RankPath?) {
        let colour = style?.colour ?? .gray
        let points = mode == .position ? trace.points : trace.timePoints
        let visibleEnd = showHead && !history.isQualifying
            ? raceTraceEnd(trace.racePlayback, at: frontier) : frontier
        let vertices = rankPath?.vertices ?? []
        let runs: [[RankVertex]]
        if rankPath != nil {
            runs = [vertices]
        } else {
            runs = traceRuns(points)
        }
        let dashed = style?.dashed == true
        let dash: [CGFloat] = dashed ? [3, 3] : []
        if visibleEnd > plot.window.lowerBound {
            var lines = context
            let left = plot.rect.minX
            let right = min(plot.rect.maxX, plot.x(visibleEnd))
            let reveal = CGRect(x: left, y: plot.rect.minY - 0.75, width: right - left, height: plot.rect.height + 1.5)
            lines.clip(to: Path(reveal))
            for run in runs {
                let stroke = visibleTrace(run, plot: plot)
                let phase = stroke.distance.truncatingRemainder(dividingBy: 6)
                lines.stroke(stroke.path, with: .color(colour.opacity(0.84)),
                             style: StrokeStyle(lineWidth: 1.4, dash: dash, dashPhase: phase))
            }
        }
        for point in points where plot.window.contains(point.x) && point.x <= visibleEnd {
            guard let value = mode.value(of: point), plot.vertical.contains(value) else { continue }
            let centre = CGPoint(x: plot.x(point.x), y: plot.y(value))
            let dark = dashed && (point.lap ?? 0).isMultiple(of: 2) == false
            drawMarker(point, at: centre, colour: colour, dark: dark,
                       isHead: showHead && !history.isQualifying && point.x == visibleEnd, in: context)
        }
        drawSplitMarkers(for: trace, points: points, in: context, plot: plot, colour: colour,
                         frontier: min(visibleEnd, rankPath?.end ?? history.end))
        if showHead, plot.window.contains(visibleEnd), visibleEnd <= (rankPath?.end ?? history.end),
           !points.contains(where: { $0.x == visibleEnd }),
           let rank = rankValue(at: visibleEnd, vertices: vertices) ?? detailValue(at: visibleEnd, points: points),
           plot.vertical.contains(rank) {
            let x = plot.x(visibleEnd)
            let y = plot.y(rank)
            let tip = CGRect(x: x - 2.4, y: y - 2.4, width: 4.8, height: 4.8)
            context.fill(Path(ellipseIn: tip), with: .color(colour))
        }
    }

    private func displayedRankPath(for driver: Int, weights: [DetailLevel: Double])
    -> Archive.PositionDetails.RankPath? {
        let levels: [DetailLevel] = [.lap, .sector, .miniSector]
        let sources = levels.compactMap { level -> (Archive.PositionDetails.RankPath, Double, DetailLevel)? in
            guard let weight = weights[level], weight > 0 else { return nil }
            let path = level == .lap ? history.overviewRanks[driver] : details?.rankPaths[level]?[driver]
            guard let path else { return nil }
            return (path, weight, level)
        }
        guard let first = sources.first else { return nil }
        if sources.count == 1 { return first.0 }
        let weightSum = sources.reduce(0.0) { $0 + $1.1 }
        var start = 0.0
        var end = 0.0
        let initial = first.0.initial
        var width = 0.0
        var events: [Double: (start: Double, end: Double, delta: Double, measured: Double, weight: Double)] = [:]
        for (path, weight, level) in sources {
            let fraction = weight / weightSum
            start += path.start * fraction
            end += path.end * fraction
            width += level.minimumWidthPerRank * fraction
            for change in path.changes {
                var event = events[change.event] ?? (0, 0, change.delta, 0, 0)
                event.start += change.start * fraction
                event.end += change.end * fraction
                event.measured += change.measured * fraction
                if level == rankResolution { event.delta = change.delta }
                event.weight += fraction
                events[change.event] = event
            }
        }
        // Match the same timed rank update across resolutions. Both pivots
        // move horizontally, carrying the intersection of reciprocal changes.
        let changes = events.keys.sorted().compactMap { key -> Archive.PositionDetails.RankChange? in
            guard key <= end, let event = events[key] else { return nil }
            return .init(event: key, start: event.start / event.weight, end: event.end / event.weight,
                         delta: event.delta, measured: unit(event.measured / event.weight))
        }
        let anchors = first.0.anchors
        let vertices = Archive.positionRankVertices(changes, initial: initial, start: start,
                                                     end: end, widthPerRank: width, anchors: anchors)
        return .init(initial: initial, start: start, end: end, changes: changes, anchors: anchors, vertices: vertices)
    }

    private func traceRuns(_ points: [History.Point]) -> [[RankVertex]] {
        var runs: [[RankVertex]] = []
        var run: [RankVertex] = []
        let stepped = mode == .position || history.isQualifying
        for point in points {
            if stepped, let last = run.last {
                run.append(.init(x: point.x, rank: last.rank))
            }
            if let value = mode.value(of: point) {
                run.append(.init(x: point.x, rank: value))
            } else if !run.isEmpty {
                runs.append(run)
                run = []
            }
        }
        if !run.isEmpty { runs.append(run) }
        return runs
    }

    private func visibleTrace(_ vertices: [RankVertex], plot: Plot) -> (path: Path, distance: CGFloat) {
        var path = Path()
        var distance: CGFloat = 0
        var entered = false
        for (a, b) in zip(vertices, vertices.dropFirst()) {
            if a.x > plot.window.upperBound { break }
            let start = CGPoint(x: plot.x(a.x), y: plot.y(a.rank))
            let end = CGPoint(x: plot.x(b.x), y: plot.y(b.rank))
            let dx = end.x - start.x
            let dy = end.y - start.y
            let length = CGFloat(hypot(Double(dx), Double(dy)))
            if b.x < plot.window.lowerBound {
                distance += length
                continue
            }
            let from = dx > 0 ? max(0, (plot.rect.minX - start.x) / dx) : 0
            let to = dx > 0 ? min(1, (plot.rect.maxX - start.x) / dx) : 1
            guard to >= from else { continue }
            if !entered {
                distance += length * from
                path.move(to: CGPoint(x: start.x + dx * from, y: start.y + dy * from))
                entered = true
            }
            path.addLine(to: CGPoint(x: start.x + dx * to, y: start.y + dy * to))
        }
        return (path, distance)
    }

    private func rankValue(at x: Double, vertices: [RankVertex]) -> Double? {
        guard let index = vertices.firstIndex(where: { $0.x >= x }) else { return vertices.last?.rank }
        let b = vertices[index]
        guard index > 0 else { return b.rank }
        let a = vertices[index - 1]
        return a.rank + (b.rank - a.rank) * (x - a.x) / (b.x - a.x)
    }

    private func drawSplitMarkers(for trace: History.Trace, points: [History.Point],
                                  in context: GraphicsContext, plot: Plot, colour: Color, frontier: Double) {
        guard plot.detail != .lap, let details else { return }
        let visible = visibleSplits(details.splits[trace.id] ?? [], in: plot.window)
        for split in visible where split.x <= frontier {
            let minor = split.segment != nil
            guard !minor || plot.detail == .miniSector,
                  let value = splitValue(at: split.x, trace: trace, points: points),
                  plot.vertical.contains(value) else { continue }
            let x = plot.x(split.x)
            let row = plot.y(value)
            let coincidesWithLap = mode == .time && !minor && points.contains {
                $0.lap != nil && abs(plot.x($0.x) - x) < 4
            }
            let y = coincidesWithLap ? row + (row - plot.rect.minY < 7 ? 6 : -6) : row
            let radius: CGFloat = split.fastest ? (minor ? 2 : 2.5) : (minor ? 0.9 : 1.4)
            let mark = Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
            context.fill(mark, with: .color(split.fastest ? .purple : colour.opacity(minor ? 0.66 : 0.93)))
        }
        if let retired = details.retirements[trace.id], plot.window.contains(retired.x), retired.x <= frontier,
           let value = mode.value(of: retired),
           plot.vertical.contains(value) {
            let x = plot.x(retired.x)
            let y = plot.y(value)
            let radius: CGFloat = 3
            stroke(from: CGPoint(x: x - radius, y: y - radius), to: CGPoint(x: x + radius, y: y + radius),
                   in: context, colour: colour)
            stroke(from: CGPoint(x: x - radius, y: y + radius), to: CGPoint(x: x + radius, y: y - radius),
                   in: context, colour: colour)
        }
    }

    private func splitValue(at x: Double, trace: History.Trace, points: [History.Point]) -> Double? {
        guard mode == .position else { return detailValue(at: x, points: points) }
        let timeline = trace.positionUpdates.isEmpty ? trace.points : trace.positionUpdates
        let rank = timeline.last { $0.x <= x }?.rank ?? trace.points.first?.rank
        return rank.map(Double.init)
    }

    private func detailValue(at x: Double, points: [History.Point]) -> Double? {
        guard let first = points.first, let last = points.last, x >= first.x, x <= last.x,
              let index = points.firstIndex(where: { $0.x >= x }) else { return nil }
        let b = points[index]
        if b.x == x || index == 0 { return mode.value(of: b) }
        let a = points[index - 1]
        guard let start = mode.value(of: a) else { return nil }
        if history.isQualifying && mode == .time { return start }
        guard let end = mode.value(of: b) else { return nil }
        return start + (end - start) * (x - a.x) / (b.x - a.x)
    }

    private func raceTraceEnd(_ samples: [History.PlaybackSample], at time: Double) -> Double {
        guard let index = samples.firstIndex(where: { $0.time > time }) else {
            return samples.last?.x ?? time
        }
        guard index > 0 else { return time }
        return samples[index - 1].position(toward: samples[index], at: time)
    }

    private func drawMarker(_ point: History.Point, at centre: CGPoint, colour: Color, dark: Bool,
                            isHead: Bool, in context: GraphicsContext) {
        if mode == .time && point.lap == nil && !point.penalised { return }
        let radius: CGFloat
        if let tyre = point.tyre {
            radius = 5
            drawTyre(tyre, at: centre, fastest: point.fastest, in: context)
        } else {
            let normalRadius: CGFloat = point.fastest ? 3.2 : 1.7
            radius = isHead ? max(2.4, normalRadius) : normalRadius
            let dot = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius,
                                             width: 2 * radius, height: 2 * radius))
            context.fill(dot, with: .color(point.fastest ? .purple : colour))
            if dark && !point.fastest { context.fill(dot, with: .color(.black.opacity(0.5))) }
        }
        if point.penalised {
            let outer = radius + 1.65
            let ring = Path(ellipseIn: CGRect(x: centre.x - outer, y: centre.y - outer,
                                              width: outer * 2, height: outer * 2))
            context.stroke(ring, with: .color(.red), lineWidth: 1.15)
        }
    }

    private func drawTyre(_ tyre: String, at point: CGPoint, fastest: Bool, in context: GraphicsContext) {
        let ring: Color
        let symbol: String
        switch tyre {
        case "HARD": ring = .white; symbol = "H"
        case "MEDIUM": ring = .yellow; symbol = "M"
        case "INTERMEDIATE": ring = .green; symbol = "I"
        case "WET": ring = .blue; symbol = "W"
        default: ring = .red; symbol = "S"
        }
        let badge = Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
        context.fill(badge, with: .color(fastest ? .purple : .black))
        context.stroke(badge, with: .color(ring), lineWidth: 1.25)
        label(symbol, in: context, at: point, colour: .white, size: 6)
    }

    private func drawFlags(in context: GraphicsContext, plot: Plot, frontier: Double) {
        for flag in history.flags {
            guard let kind = FlagKind(flag.state) else { continue }
            let start = max(flag.start, plot.window.lowerBound)
            let end = min(flag.end, frontier, plot.window.upperBound)
            guard end > start else { continue }
            let x = plot.x(start)
            let rect = CGRect(x: x, y: plot.rect.minY, width: plot.x(end) - x, height: plot.rect.height)
            switch kind {
            case .safetyCar, .virtualSafetyCar:
                drawFlagStripes(kind, in: context, plot: plot, rect: rect, start: start, end: end)
            case .yellow, .red:
                context.fill(Path(rect), with: .color(kind.colour.opacity(0.15)))
            }
        }
    }

    private func drawFlagStripes(_ kind: FlagKind, in context: GraphicsContext, plot: Plot,
                                 rect: CGRect, start: Double, end: Double) {
        let width = 0.20
        let slant = 0.85
        let first = Int(floor((start - slant) / width))
        let last = Int(ceil(end / width))
        var layer = context
        layer.clip(to: Path(rect))
        var yellow = Path()
        var alternate = Path()
        for index in first..<last {
            let left = Double(index) * width
            let right = Double(index + 1) * width
            var band = Path()
            band.move(to: CGPoint(x: plot.x(left), y: rect.maxY))
            band.addLine(to: CGPoint(x: plot.x(right), y: rect.maxY))
            band.addLine(to: CGPoint(x: plot.x(right + slant), y: rect.minY))
            band.addLine(to: CGPoint(x: plot.x(left + slant), y: rect.minY))
            band.closeSubpath()
            if index.isMultiple(of: 2) { yellow.addPath(band) }
            else { alternate.addPath(band) }
        }
        layer.fill(yellow, with: .color(.yellow.opacity(kind == .safetyCar ? 0.20 : 0.13)))
        layer.fill(alternate, with: .color(kind == .safetyCar ? .orange.opacity(0.23) : .yellow.opacity(0.06)))
    }

    private func drawFlagTimeline(in context: GraphicsContext, plot: Plot, frontier: Double) {
        let y = plot.rect.maxY + (history.isQualifying ? 37 : 26) + plot.detailInset
        var labelEdge = -CGFloat.infinity
        for flag in history.flags {
            guard let kind = FlagKind(flag.state) else { continue }
            let from = max(flag.start, plot.window.lowerBound)
            let to = min(flag.end, plot.window.upperBound, frontier)
            guard to > from else { continue }
            let left = plot.x(from)
            let right = plot.x(to)
            var line = Path()
            line.move(to: CGPoint(x: left, y: y))
            line.addLine(to: CGPoint(x: right, y: y))
            if from == flag.start {
                line.move(to: CGPoint(x: left, y: y - 3))
                line.addLine(to: CGPoint(x: left, y: y + 3))
            }
            if to == flag.end {
                line.move(to: CGPoint(x: right, y: y - 3))
                line.addLine(to: CGPoint(x: right, y: y + 3))
            }
            context.stroke(line, with: .color(kind.colour), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            if let title = kind.title(zones: flag.zones) {
                let middle = plot.x((flag.start + flag.end) / 2)
                let x = min(right, max(left, middle))
                let halfWidth = CGFloat(title.count) * 2.5
                guard x - halfWidth > labelEdge + 3 else { continue }
                label(title, in: context, at: CGPoint(x: x, y: y + 8), colour: kind.colour, size: 8)
                labelEdge = x + halfWidth
            }
        }
    }

    private func stroke(from start: CGPoint, to end: CGPoint, in context: GraphicsContext,
                        colour: Color, dash: [CGFloat] = []) {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        context.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: 1, dash: dash))
    }

    private func label(_ value: String, in context: GraphicsContext, at point: CGPoint,
                       anchor: UnitPoint = .center, colour: Color = .secondary,
                       size: CGFloat = 9, opacity: Double = 1) {
        let text = Text(verbatim: value).font(.system(size: size, weight: .medium, design: .monospaced))
            .foregroundColor(colour.opacity(opacity))
        context.draw(context.resolve(text), at: point, anchor: anchor)
    }

    private func unit(_ value: Double) -> Double { min(1, max(0, value)) }
}

private struct HomeTyreChartTiming {
    let compounds: Int

    static let legendStep: TimeInterval = 0.055
    static let legendDuration: TimeInterval = 0.17
    static let compoundStep: TimeInterval = 0.085
    static let eraseDuration: TimeInterval = 0.65
    static let legendTransitionDuration: TimeInterval = 0.26

    var gridStart: TimeInterval { Double(compounds + 2) * Self.legendStep + Self.legendDuration + 0.03 }
    var dataStart: TimeInterval { gridStart + 0.46 }
    var duration: TimeInterval { dataStart + Double(max(0, compounds - 1)) * Self.compoundStep + 1.20 }
}

private struct HomeTyreEntry: ViewModifier {
    let start: Date?
    let delay: TimeInterval
    let offset: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var amount: CGFloat?
    private let duration = HomeTyreChartTiming.legendDuration

    private var progress: CGFloat {
        if reduceMotion { return 1 }
        guard let start else { return 0 }
        if let amount { return amount }
        let elapsed = Date.now.timeIntervalSince(start) - delay
        return CGFloat(min(1, max(0, elapsed / duration)))
    }

    func body(content: Content) -> some View {
        let visible = progress
        return content
            .opacity(Double(visible))
            .offset(x: offset.width * (1 - visible), y: offset.height * (1 - visible))
            .allowsHitTesting(visible > 0.2)
            .task(id: start) { await appear() }
    }

    private func appear() async {
        guard !reduceMotion else { amount = 1; return }
        guard let start else { amount = nil; return }
        let elapsed = Date.now.timeIntervalSince(start) - delay
        amount = CGFloat(min(1, max(0, elapsed / duration)))
        if elapsed >= duration { return }
        do {
            if elapsed < 0 { try await Task.sleep(for: .seconds(-elapsed)) }
            withAnimation(.easeOut(duration: min(duration, duration - max(0, elapsed)))) { amount = 1 }
        } catch { return }
    }
}

private struct HomeLapTrendChart: View {
    struct Point: Equatable {
        let lap: Int
        let value: Double
    }

    struct Series: Equatable {
        let id: String
        let label: String
        let colour: Color
        let dashed: Bool
        let points: [Point]
        var trend: Polynomial? = nil
    }

    struct Polynomial: Equatable {
        let centre: Double
        let scale: Double
        let cubic: Double
        let quadratic: Double
        let linear: Double
        let constant: Double
        let domain: ClosedRange<Int>
        let supportedRanges: [ClosedRange<Int>]

        func value(at lap: Double) -> Double {
            let x = (lap - centre) / scale
            return ((cubic * x + quadratic) * x + linear) * x + constant
        }

        func slope(at lap: Double) -> Double {
            let x = (lap - centre) / scale
            return ((3 * cubic * x + 2 * quadratic) * x + linear) / scale
        }

        var extrema: [Double] {
            let start = Double(domain.lowerBound)
            let end = Double(domain.upperBound)
            let roots: [Double]
            if abs(cubic) < 1e-10 {
                roots = abs(quadratic) < 1e-10 ? [] : [-linear / (2 * quadratic)]
            } else {
                let discriminant = quadratic * quadratic - 3 * cubic * linear
                if discriminant >= 0 {
                    let offset = sqrt(discriminant)
                    roots = [(-quadratic - offset) / (3 * cubic), (-quadratic + offset) / (3 * cubic)]
                } else {
                    roots = []
                }
            }
            let turningPoints = roots.map { centre + scale * $0 }.filter { start < $0 && $0 < end }
            return ([start, end] + turningPoints).map { value(at: $0) }
        }

        var equation: String {
            let a = cubic / (scale * scale * scale)
            let b = quadratic / (scale * scale) - 3 * centre * a
            let c = linear / scale - 2 * centre * b - 3 * centre * centre * a
            let d = constant - ((a * centre + b) * centre + c) * centre
            if cubic == 0 {
                if quadratic == 0 { return String(format: "Δt = %.4f n %+.3f s", c, d) }
                return String(format: "Δt = %.5f n² %+.4f n %+.3f s", b, c, d)
            }
            return String(format: "Δt = %.6g n³ %+.5g n² %+.4g n %+.3f s", a, b, c, d)
        }
    }

    let series: [Series]
    let firstLap: Int
    let verticalTicks: [Double]
    let axisTitle: String
    let zeroLine: Double?
    var lapTickInterval: Int? = nil
    var legendBelow = false
    var animatesEntrance = false
    var animationStart: Date? = nil
    var loading = false
    let format: (Double) -> String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animating = false
    @State private var highlighted: String?
    @State private var displayed: Snapshot?
    @State private var transition: SessionTransition?
    @State private var completedEntrance = false
    @ScaledMetric(relativeTo: .caption2) private var legendFontSize: CGFloat = 11

    private struct Snapshot: Equatable {
        let series: [Series]
        let ticks: [Double]
    }

    private struct Update: Equatable {
        let snapshot: Snapshot
        let entrance: Date?
    }

    private struct Scale {
        let lower: Double
        let upper: Double
    }

    private struct SessionTransition {
        enum Phase: Equatable { case erasing, legend, drawing }
        let phase: Phase
        let startedAt: Date
        var from: Scale? = nil
        var to: Scale? = nil
        var previousTicks: [Double] = []
        var targetTicks: [Double] = []
        var revealFrom: TimeInterval = 0
    }

    private var incoming: Snapshot { Snapshot(series: series, ticks: verticalTicks) }
    private var current: Snapshot { animatesEntrance ? displayed ?? incoming : incoming }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            plot
            if legendBelow { bottomLegend }
        }
        .task(id: Update(snapshot: incoming, entrance: animationStart)) { await updateChart() }
    }

    private func updateChart() async {
        let target = incoming
        guard animatesEntrance, !reduceMotion else {
            displayed = target
            transition = nil
            animating = false
            return
        }
        if displayed == nil || (displayed == target && transition == nil) {
            displayed = target
            await finishInitialEntrance()
            return
        }
        let now = Date.now
        let source = current
        let timing = HomeTyreChartTiming(compounds: source.series.count)
        if source.series.isEmpty {
            animating = true
            do {
                if let animationStart, !completedEntrance {
                    let gridEnd = animationStart.addingTimeInterval(timing.dataStart)
                    let remaining = gridEnd.timeIntervalSinceNow
                    if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
                }
                try await presentReplacement(target)
            } catch { return }
            await drawReplacement(target)
            return
        }
        let fromElapsed = min(timing.duration, max(timing.dataStart, dataElapsed(at: now, snapshot: source)))
        let from = displayedScale(at: now, snapshot: source)
        let to = scale(for: target)
        transition = SessionTransition(phase: .erasing, startedAt: now, from: from, to: to,
                                       previousTicks: source.ticks, targetTicks: target.ticks,
                                       revealFrom: fromElapsed)
        animating = true
        do {
            try await Task.sleep(for: .seconds(HomeTyreChartTiming.eraseDuration))
            try await presentReplacement(target)
        } catch { return }
        await drawReplacement(target)
    }

    private func presentReplacement(_ target: Snapshot) async throws {
        try Task.checkCancellation()
        withAnimation(.easeInOut(duration: HomeTyreChartTiming.legendTransitionDuration)) {
            displayed = target
            transition = SessionTransition(phase: .legend, startedAt: .now)
            if !target.series.contains(where: { $0.id == highlighted }) { highlighted = nil }
        }
        try await Task.sleep(for: .seconds(HomeTyreChartTiming.legendTransitionDuration))
    }

    private func finishInitialEntrance() async {
        guard let animationStart else { animating = false; return }
        let timing = HomeTyreChartTiming(compounds: current.series.count)
        let duration = current.series.isEmpty ? timing.dataStart : timing.duration
        let end = animationStart.addingTimeInterval(duration)
        let remaining = end.timeIntervalSinceNow
        animating = remaining > 0
        if remaining > 0 {
            do { try await Task.sleep(for: .seconds(remaining)) }
            catch { return }
        }
        if !Task.isCancelled {
            animating = false
            completedEntrance = true
        }
    }

    private func drawReplacement(_ snapshot: Snapshot) async {
        guard !Task.isCancelled else { return }
        transition = SessionTransition(phase: .drawing, startedAt: .now)
        animating = true
        let timing = HomeTyreChartTiming(compounds: snapshot.series.count)
        do { try await Task.sleep(for: .seconds(timing.duration - timing.dataStart)) }
        catch { return }
        guard !Task.isCancelled else { return }
        completedEntrance = true
        transition = nil
        animating = false
    }

    private func scale(for snapshot: Snapshot) -> Scale {
        Scale(lower: snapshot.ticks.min() ?? 0, upper: snapshot.ticks.max() ?? 1)
    }

    private func eraseProgress(at now: Date) -> Double {
        guard let transition, transition.phase == .erasing else { return 1 }
        return min(1, max(0, now.timeIntervalSince(transition.startedAt) / HomeTyreChartTiming.eraseDuration))
    }

    private func displayedScale(at now: Date, snapshot: Snapshot) -> Scale {
        guard let transition, transition.phase == .erasing,
              let from = transition.from, let to = transition.to else { return scale(for: snapshot) }
        let t = eraseProgress(at: now)
        let amount = t * t * (3 - 2 * t)
        return Scale(lower: from.lower + (to.lower - from.lower) * amount,
                     upper: from.upper + (to.upper - from.upper) * amount)
    }

    private func dataElapsed(at now: Date, snapshot: Snapshot) -> TimeInterval {
        if !animatesEntrance || reduceMotion { return .infinity }
        let timing = HomeTyreChartTiming(compounds: snapshot.series.count)
        guard let transition else {
            return completedEntrance ? .infinity : animationStart.map { now.timeIntervalSince($0) } ?? 0
        }
        switch transition.phase {
        case .erasing:
            return timing.dataStart + (transition.revealFrom - timing.dataStart) * (1 - eraseProgress(at: now))
        case .legend:
            return timing.dataStart
        case .drawing:
            return timing.dataStart + now.timeIntervalSince(transition.startedAt)
        }
    }

    private struct PlotGeometry {
        let rect: CGRect
        let lastLap: Int
        let firstLap: Int
        let minimum: Double
        let maximum: Double

        func x(_ lap: Double) -> CGFloat {
            guard lastLap > firstLap else { return rect.midX }
            let fraction = (lap - Double(firstLap)) / Double(lastLap - firstLap)
            return rect.minX + rect.width * CGFloat(fraction)
        }

        func y(_ value: Double) -> CGFloat {
            guard maximum > minimum else { return rect.midY }
            let fraction = (value - minimum) / (maximum - minimum)
            return rect.maxY - rect.height * CGFloat(fraction)
        }

        func point(_ point: Point) -> CGPoint {
            CGPoint(x: x(Double(point.lap)), y: y(point.value))
        }
    }

    private struct Reveal {
        let elapsed: TimeInterval
        let timing: HomeTyreChartTiming
        var gridElapsed: TimeInterval? = nil

        func progress(after delay: TimeInterval, over duration: TimeInterval) -> Double {
            min(1, max(0, (elapsed - delay) / duration))
        }

        func gridProgress(after delay: TimeInterval, over duration: TimeInterval) -> Double {
            min(1, max(0, ((gridElapsed ?? elapsed) - delay) / duration))
        }
    }

    private var plot: some View {
        GeometryReader { viewport in
            let left: CGFloat = legendBelow ? 4 : (zeroLine == nil ? 43 : 78)
            let height = viewport.size.height - 47
            let pitch = min(17, max(0, height) / CGFloat(max(1, current.series.count)))
            drawingView(size: viewport.size)
                .contentShape(Rectangle())
                .simultaneousGesture(SpatialTapGesture().onEnded { value in
                    let row = value.location.y - 10
                    guard !legendBelow, value.location.x < left, pitch > 0, row >= 0,
                          row < CGFloat(current.series.count) * pitch else { return }
                    let id = current.series[Int(row / pitch)].id
                    highlighted = highlighted == id ? nil : id
                })
        }
        .padding(.bottom, legendBelow ? 0 : 42)
        .overlay(alignment: .bottomLeading) {
            if !legendBelow, let trace = series.first(where: { $0.id == highlighted }), let trend = trace.trend {
                Text(verbatim: trend.equation)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(trace.colour)
                    .padding(.bottom, 24)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(Text(axisTitle))
        .accessibilityValue(Text(current.series.map(\.label).joined(separator: ", ")))
    }

    private func drawingView(size: CGSize) -> some View {
        let paused = !animating || reduceMotion
        let snapshot = current
        let schedule: AnimationTimelineSchedule = .animation(minimumInterval: 1.0 / 60.0, paused: paused)
        return SwiftUI.TimelineView(schedule) { timeline in
            let now: Date = paused ? Date.now : timeline.date
            let elapsed = dataElapsed(at: now, snapshot: snapshot)
            let gridTime: TimeInterval? = transition == nil && !completedEntrance ? nil : .infinity
            let reveal = Reveal(elapsed: elapsed, timing: HomeTyreChartTiming(compounds: snapshot.series.count),
                                gridElapsed: gridTime)
            Canvas { context, _ in drawPlot(snapshot, in: context, size: size, now: now, reveal: reveal) }
                .overlay {
                    if loading && snapshot.series.isEmpty && elapsed >= reveal.timing.dataStart {
                        ProgressView("Chargement des chronos…").font(.footnote)
                    }
                }
        }
    }

    private func drawPlot(_ snapshot: Snapshot, in context: GraphicsContext, size: CGSize, now: Date, reveal: Reveal) {
        let left: CGFloat = legendBelow ? 4 : (zeroLine == nil ? 43 : 78)
        let plot = CGRect(x: left, y: 10, width: size.width - left - 45, height: size.height - 47)
        guard plot.width > 0, plot.height > 0 else { return }
        let scale = displayedScale(at: now, snapshot: snapshot)
        let last = snapshot.series.compactMap { $0.points.map(\.lap).max() }.max()
            ?? (animatesEntrance ? firstLap + 19 : firstLap)
        let geometry = PlotGeometry(rect: plot, lastLap: last, firstLap: firstLap,
                                    minimum: scale.lower, maximum: scale.upper)
        drawGrid(snapshot, in: context, geometry: geometry, now: now, reveal: reveal)
        if snapshot.series.isEmpty && !loading && incoming.series.isEmpty {
            drawLabel("Aucune donnée pour cette sélection.", in: context,
                      at: CGPoint(x: plot.midX, y: plot.midY), size: 11)
        }

        let pitch = min(17, plot.height / CGFloat(max(1, snapshot.series.count)))
        var traces = context
        traces.clip(to: Path(plot.insetBy(dx: -2, dy: -2)))
        for (index, trace) in snapshot.series.enumerated() {
            let colour = trace.colour.opacity(highlighted == nil || highlighted == trace.id ? 1 : 0.2)
            let dash: [CGFloat] = trace.dashed ? [3, 3] : []
            if !legendBelow {
                let row = plot.minY + (CGFloat(index) + 0.5) * pitch
                drawLabel(trace.label, in: context, at: CGPoint(x: 0, y: row), anchor: .leading,
                          colour: colour, size: min(9, pitch))
                drawLine(from: CGPoint(x: left - 17, y: row), to: CGPoint(x: left - 4, y: row),
                         in: context, colour: colour, dash: dash)
            }
            let start = reveal.timing.dataStart + Double(index) * HomeTyreChartTiming.compoundStep
            drawObservations(trace, in: traces, geometry: geometry, colour: colour, dash: dash,
                             start: start, reveal: reveal)
            if let trend = trace.trend {
                let progress = reveal.progress(after: start + 0.64, over: 0.55)
                drawTrend(trend, in: traces, geometry: geometry, colour: colour, progress: progress)
            }
        }
    }

    private struct GridTick {
        let value: Double
        let opacity: Double
    }

    private func gridTicks(_ snapshot: Snapshot, at now: Date) -> [GridTick] {
        guard let transition, transition.phase == .erasing else {
            return snapshot.ticks.map { GridTick(value: $0, opacity: 1) }
        }
        let previous = Set(transition.previousTicks)
        let next = Set(transition.targetTicks)
        let t = eraseProgress(at: now)
        return previous.union(next).sorted().map { value in
            let alpha: Double
            if previous.contains(value) && next.contains(value) { alpha = 1 }
            else if previous.contains(value) { alpha = 1 - t }
            else { alpha = t }
            return GridTick(value: value, opacity: alpha)
        }
    }

    private func drawGrid(_ snapshot: Snapshot, in context: GraphicsContext, geometry: PlotGeometry,
                          now: Date, reveal: Reveal) {
        let plot = geometry.rect
        let start = reveal.timing.gridStart
        let axis = reveal.gridProgress(after: start, over: 0.22)
        if animatesEntrance {
            drawLine(from: CGPoint(x: plot.minX, y: plot.maxY),
                     to: CGPoint(x: plot.minX + plot.width * CGFloat(axis), y: plot.maxY),
                     in: context, colour: .white.opacity(0.35 * axis))
            drawLine(from: CGPoint(x: plot.minX, y: plot.maxY),
                     to: CGPoint(x: plot.minX, y: plot.maxY - plot.height * CGFloat(axis)),
                     in: context, colour: .white.opacity(0.35 * axis))
        }

        for tick in gridTicks(snapshot, at: now) {
            let value = tick.value
            let raw = geometry.y(value)
            let level = min(plot.maxY, max(plot.minY, raw))
            let edgeOpacity = max(0, 1 - Double(abs(raw - level)) / 16)
            let tickOpacity = tick.opacity * edgeOpacity
            guard tickOpacity > 0 else { continue }
            let fraction = Double((plot.maxY - level) / plot.height)
            let delay = start + fraction * 0.22
            let progress = reveal.gridProgress(after: delay, over: 0.22)
            let opacity = reveal.gridProgress(after: delay, over: 0.09) * tickOpacity
            drawLine(from: CGPoint(x: plot.minX, y: level),
                     to: CGPoint(x: plot.minX + plot.width * CGFloat(progress), y: level),
                     in: context, colour: .white.opacity((value == zeroLine ? 0.45 : 0.13) * progress * tickOpacity))
            if !snapshot.series.isEmpty {
                drawLabel(format(value), in: context, at: CGPoint(x: plot.maxX + 5, y: level),
                          anchor: .leading, opacity: opacity)
            }
        }
        for lap in lapTicks(last: geometry.lastLap) {
            let column = geometry.x(Double(lap))
            let fraction = Double((column - plot.minX) / plot.width)
            let delay = start + fraction * 0.22
            let progress = reveal.gridProgress(after: delay, over: 0.22)
            drawLine(from: CGPoint(x: column, y: plot.maxY),
                     to: CGPoint(x: column, y: plot.maxY - plot.height * CGFloat(progress)),
                     in: context, colour: .white.opacity(0.1 * progress))
            if !snapshot.series.isEmpty {
                drawLabel(String(lap), in: context, at: CGPoint(x: column, y: plot.maxY + 11),
                          opacity: reveal.gridProgress(after: delay, over: 0.09))
            }
        }
        drawLabel(axisTitle, in: context, at: CGPoint(x: plot.midX, y: plot.maxY + 25),
                  opacity: reveal.gridProgress(after: start, over: 0.15))
    }

    private func lapTicks(last: Int) -> [Int] {
        if let interval = lapTickInterval {
            let firstTick = ((firstLap + interval - 1) / interval) * interval
            let ticks = Array(stride(from: firstTick, through: last, by: interval))
            return ticks.isEmpty ? [firstLap] : ticks
        }
        let step = max(1, Int(ceil(Double(last - firstLap) / 5)))
        var ticks = Array(stride(from: firstLap, through: last, by: step))
        if let end = ticks.last, end < last {
            if end > firstLap && last - end < max(2, step / 2) { ticks.removeLast() }
            ticks.append(last)
        }
        return ticks
    }

    private func drawObservations(_ trace: Series, in context: GraphicsContext, geometry: PlotGeometry,
                                  colour: Color, dash: [CGFloat], start: TimeInterval, reveal: Reveal) {
        guard let first = trace.points.first, let last = trace.points.last else { return }
        let span = Double(max(1, last.lap - first.lap))
        let observed = colour.opacity(lapTickInterval == nil ? 1 : 0.35)
        for (index, point) in trace.points.enumerated() {
            let onset = start + Double(point.lap - first.lap) / span * 0.48
            let alpha = reveal.progress(after: onset, over: 0.07)
            let at = geometry.point(point)
            if index > 0, trace.points[index - 1].lap == point.lap - 1 {
                let progress = reveal.progress(after: onset + 0.045, over: 0.08)
                if progress > 0 {
                    let from = geometry.point(trace.points[index - 1])
                    let to = CGPoint(x: from.x + (at.x - from.x) * CGFloat(progress),
                                     y: from.y + (at.y - from.y) * CGFloat(progress))
                    drawLine(from: from, to: to, in: context, colour: observed.opacity(progress), width: 1.25, dash: dash)
                }
            }
            if alpha > 0 {
                let dot = CGRect(x: at.x - 1.5, y: at.y - 1.5, width: 3, height: 3)
                context.fill(Path(ellipseIn: dot), with: .color(observed.opacity(alpha)))
            }
        }
    }

    private func drawTrend(_ trend: Polynomial, in context: GraphicsContext, geometry: PlotGeometry,
                           colour: Color, progress: Double) {
        guard progress > 0 else { return }
        let first = Double(trend.domain.lowerBound)
        let last = first + Double(trend.domain.upperBound - trend.domain.lowerBound) * progress
        let dashed = curve(trend, ranges: [trend.domain], through: last, geometry: geometry)
        let supported = curve(trend, ranges: trend.supportedRanges, through: last, geometry: geometry)
        let fade = min(1, progress * 8)
        context.stroke(dashed, with: .color(colour.opacity(0.8 * fade)),
                       style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
        context.stroke(supported, with: .color(colour.opacity(fade)), lineWidth: 2.5)
    }

    private func curve(_ trend: Polynomial, ranges: [ClosedRange<Int>], through last: Double,
                       geometry: PlotGeometry) -> Path {
        var path = Path()
        for range in ranges {
            let start = Double(range.lowerBound)
            let end = min(Double(range.upperBound), last)
            guard end > start else { continue }
            let third = (end - start) / 3
            let x1 = geometry.x(start)
            let x2 = geometry.x(end)
            let thirdX = (x2 - x1) / 3
            let y1 = trend.value(at: start)
            let y2 = trend.value(at: end)
            let c1 = CGPoint(x: x1 + thirdX, y: geometry.y(y1 + third * trend.slope(at: start)))
            let c2 = CGPoint(x: x2 - thirdX, y: geometry.y(y2 - third * trend.slope(at: end)))
            path.move(to: CGPoint(x: x1, y: geometry.y(y1)))
            path.addCurve(to: CGPoint(x: x2, y: geometry.y(y2)), control1: c1, control2: c2)
        }
        return path
    }

    private func drawLabel(_ value: String, in context: GraphicsContext, at point: CGPoint,
                           anchor: UnitPoint = .center, colour: Color = .secondary,
                           size: CGFloat = 9, opacity: Double = 1) {
        let text = Text(verbatim: value)
            .font(.system(size: size, weight: .medium, design: .monospaced)).foregroundColor(colour)
        var layer = context
        layer.opacity = opacity
        layer.draw(layer.resolve(text), at: point, anchor: anchor)
    }

    private func drawLine(from start: CGPoint, to end: CGPoint, in context: GraphicsContext,
                          colour: Color, width: CGFloat = 1, dash: [CGFloat] = []) {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        context.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: width, dash: dash))
    }

    private var bottomLegend: some View {
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geometry in
                compoundLegend(width: geometry.size.width)
            }
            .frame(height: 24)
            HStack(spacing: 12) {
                styleKey("Données", width: 1, dash: [], opacity: 0.4)
                    .modifier(HomeTyreEntry(start: animationStart,
                                            delay: Double(current.series.count) * HomeTyreChartTiming.legendStep,
                                            offset: CGSize(width: -12, height: 0)))
                styleKey("Tendance", width: 2.5, dash: [], opacity: 1)
                    .modifier(HomeTyreEntry(start: animationStart,
                                            delay: Double(current.series.count + 1) * HomeTyreChartTiming.legendStep,
                                            offset: CGSize(width: -12, height: 0)))
                styleKey("Peu de données", width: 2, dash: [4, 3], opacity: 0.8)
                    .modifier(HomeTyreEntry(start: animationStart,
                                            delay: Double(current.series.count + 2) * HomeTyreChartTiming.legendStep,
                                            offset: CGSize(width: -12, height: 0)))
            }
            if let trace = current.series.first(where: { $0.id == highlighted }), let trend = trace.trend {
                Text(verbatim: trend.equation)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(trace.colour)
                    .lineLimit(2)
            }
        }
    }

    private func compoundLegend(width: CGFloat) -> some View {
        let traces = current.series
        let fontSize = fittedLegendFont(traces, width: width)
        return HStack(spacing: 14) {
            ForEach(traces, id: \.id) { trace in
                compoundLegendButton(trace, fontSize: fontSize, index: traces.firstIndex(where: { $0.id == trace.id }) ?? 0)
                    .transition(.offset(x: -12).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func compoundLegendButton(_ trace: Series, fontSize: CGFloat, index: Int) -> some View {
        Button {
            HomeHaptics.selection()
            highlighted = highlighted == trace.id ? nil : trace.id
        } label: {
            HStack(spacing: 6) {
                keyLine(colour: trace.colour, width: 2.5, dash: [])
                Text(verbatim: trace.label)
                    .font(.system(size: fontSize))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .foregroundStyle(trace.colour)
            .opacity(highlighted == nil || highlighted == trace.id ? 1 : 0.3)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(HomeTyreEntry(start: animationStart, delay: Double(index) * HomeTyreChartTiming.legendStep,
                                offset: CGSize(width: -12, height: 0)))
        .accessibilityAddTraits(highlighted == trace.id ? .isSelected : [])
    }

    private func fittedLegendFont(_ traces: [Series], width: CGFloat) -> CGFloat {
        let font = UIFont.systemFont(ofSize: legendFontSize)
        let textWidth = traces.reduce(CGFloat.zero) { total, trace in
            total + (trace.label as NSString).size(withAttributes: [.font: font]).width
        }
        let fixedWidth = CGFloat(traces.count) * 25 + CGFloat(max(0, traces.count - 1)) * 14
        let ratio = min(1, max(0, width - fixedWidth) / max(1, textWidth))
        return max(6, legendFontSize * ratio)
    }

    private func styleKey(_ title: LocalizedStringKey, width: CGFloat, dash: [CGFloat], opacity: Double) -> some View {
        HStack(spacing: 5) {
            keyLine(colour: .white.opacity(opacity), width: width, dash: dash)
            Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private func keyLine(colour: Color, width: CGFloat, dash: [CGFloat]) -> some View {
        Path { path in
            path.move(to: CGPoint(x: 0, y: 4))
            path.addLine(to: CGPoint(x: 19, y: 4))
        }
        .stroke(colour, style: StrokeStyle(lineWidth: width, dash: dash))
        .frame(width: 19, height: 8)
    }

}

private struct HomeSessionResultsCard: View {
    let session: HomeSessionArchive.Session
    let serverURL: URL
    let eventTitle: String
    let documents: [HomeFIADecisions.Document]
    let onLapReplay: (HomeLapReplayRequest) -> Void

    @ScaledMetric(relativeTo: .caption) private var rowHeight: CGFloat = 29
    @State private var results: HomeSessionArchive.Results?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Résultats").font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if let results, !results.replayRows.isEmpty {
                    Button {
                        HomeHaptics.navigation()
                        onLapReplay(HomeLapReplayRequest(session: session, serverURL: serverURL,
                                                        eventTitle: eventTitle, results: results))
                    } label: {
                        Label("Afficher sur la carte", systemImage: "map")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.cyan)
                }
            }
            if let results {
                if results.rows.isEmpty {
                    Text("Aucun résultat de chronométrage disponible.").font(.footnote)
                } else {
                    columns("Pos.", "Pilote", "Meilleur tour")
                        .font(.caption2.bold()).foregroundStyle(.secondary)
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(results.rows.enumerated()), id: \.element.id) { index, row in
                                let position = row.position ?? (session.usesFinishOrder || row.best == nil ? nil : index + 1)
                                let best = row.best?.lapDuration.map(HomeSessionArchive.formatted) ?? "—"
                                columns(position.map { String($0) } ?? "—", row.name, best)
                                    .frame(height: rowHeight)
                                    .background(.white.opacity(index.isMultiple(of: 2) ? 0.045 : 0))
                            }
                        }
                    }
                    .frame(height: min(8, CGFloat(results.rows.count)) * rowHeight)
                    Text(results.validityChecked
                         ? "Classement reconstruit à partir du chronométrage."
                         : "Chronométrage brut · validation des tours indisponible.")
                        .font(.caption2).foregroundStyle(.secondary)
                    if results.replayRows.isEmpty {
                        Text("Carte indisponible : les tours ne sont pas horodatés.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    if !results.validityChecked {
                        Button("Revérifier les tours") {
                            HomeHaptics.selection()
                            retry += 1
                        }.font(.caption2)
                    }
                }
            } else if failed {
                Text("Résultats indisponibles.").font(.footnote).foregroundStyle(.secondary)
                Button("Réessayer") {
                    HomeHaptics.selection()
                    retry += 1
                }.font(.caption)
            } else {
                ProgressView("Chargement des résultats…").font(.footnote)
            }
        }
        .padding(12)
        .modifier(HomeGlass(radius: 18))
        .task(id: Request(retry: retry, documents: documents.map(\.id))) {
            failed = false
            do {
                let loaded = try await HomeSessionArchive.results(for: session, serverURL: serverURL, documents: documents)
                try Task.checkCancellation()
                results = loaded
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private struct Request: Hashable {
        let retry: Int
        let documents: [String]
    }

    private func columns(_ position: String, _ driver: String, _ time: String) -> some View {
        HStack(spacing: 8) {
            Text(position).frame(width: 30, alignment: .leading)
            Text(driver).lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(time).monospacedDigit().lineLimit(1)
                .frame(minWidth: 74, alignment: .trailing)
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }
}

private struct HomeBestLapReplay: View {
    typealias Archive = HomeSessionArchive

    let session: Archive.Session
    let serverURL: URL
    let eventTitle: String
    let rows: [Archive.Row]
    let onClose: () -> Void

    @Environment(\.appBottomMenuBottomSpace) private var menuBottomSpace
    @State private var traces: [Archive.Trace] = []
    @State private var comparisonClocks: [Int: CircuitComparisonClock]?
    @State private var circuitLaps: [CircuitLapComparison.Lap] = []
    @State private var timing: [Int: LapTiming] = [:]

    nonisolated private struct MiniSectorID: Hashable, Comparable {
        let sector: Int
        let index: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.sector, lhs.index) < (rhs.sector, rhs.index)
        }
    }

    private struct Split {
        let duration: TimeInterval
        let completedAt: TimeInterval
    }

    private struct LapTiming {
        var miniSectors: [MiniSectorID: Split] = [:]
        var sectors: [Int: Split] = [:]
    }
    @State private var hidden: Set<Int> = []
    @State private var didApplyDefaultDrivers = false
    @State private var duel = false
    @State private var left: Int?
    @State private var right: Int?
    @State private var cursor: Double = -circuitComparisonLeadIn
    @State private var playbackAnchor: Date?
    @State private var playbackStartCursor: Double = -circuitComparisonLeadIn
    @State private var isLoading = true
    @State private var retry = 0
    @State private var showsDrivers = false

    private var availableTraces: [Archive.Trace] {
        guard let comparisonClocks else { return [] }
        return traces.filter { comparisonClocks[$0.id] != nil }
    }

    private var shown: [Archive.Trace] {
        availableTraces.filter { duel ? ($0.id == left || $0.id == right) : !hidden.contains($0.id) }
    }

    private var duration: Double { shown.map(\.duration).max() ?? 0 }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            map
        }
        .overlay(alignment: .top) {
            VStack(alignment: .leading, spacing: 7) {
                header
                if duel { duelPickers }
                if isLoading {
                    Label("Chargement des voitures…", systemImage: "car")
                        .font(.caption2)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .modifier(CircuitControlGlass(shape: Capsule()))
                } else if traces.isEmpty {
                    Button("GPS indisponible · Réessayer") {
                        HomeHaptics.selection()
                        retry += 1
                    }
                        .font(.caption2)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .modifier(CircuitControlGlass(shape: Capsule()))
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
        }
        .overlay(alignment: .bottomLeading) {
            if comparisonClocks != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if duel, let left, let right,
                       let first = availableTraces.first(where: { $0.id == left }),
                       let second = availableTraces.first(where: { $0.id == right }) {
                        duelTelemetry(first, second)
                    }
                    if !duel, shown.isEmpty || availableTraces.count < rows.count {
                        Text(shown.isEmpty ? "Aucun pilote sélectionné."
                             : "\(rows.count - availableTraces.count) tour(s) indisponible(s) sur la carte.")
                            .font(.caption2)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .modifier(CircuitControlGlass(shape: Capsule()))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, (duel ? 56 : 68) + menuBottomSpace)
            }
        }
        .preferredColorScheme(.dark)
        .accessibilityHidden(showsDrivers)
        .overlay {
            if showsDrivers {
                HomeDriverMetricSheet(close: { showsDrivers = false }) { _, scrollDrag, atTop, dismissPanel in
                    driverFilters(close: dismissPanel)
                        .onScrollGeometryChange(for: Bool.self) { geometry in
                            geometry.contentOffset.y <= -geometry.contentInsets.top + 1
                        } action: { _, top in
                            atTop.wrappedValue = top
                        }
                        .simultaneousGesture(scrollDrag)
                }
                .transition(.identity)
            }
        }
        .task(id: retry) { await load() }
        .task(id: playbackAnchor) {
            guard let anchor = playbackAnchor else { return }
            let initial = playbackStartCursor
            while !Task.isCancelled, playbackAnchor == anchor {
                cursor = min(duration, initial + max(0, Date().timeIntervalSince(anchor)))
                if cursor >= duration {
                    playbackAnchor = nil
                    return
                }
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
            }
        }
        .onChange(of: duration) { _, maximum in
            if cursor > maximum { seek(maximum) }
        }
        .onDisappear { playbackAnchor = nil }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button {
                HomeHaptics.navigation()
                onClose()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .modifier(CircuitControlGlass(shape: Circle()))
            }
            .accessibilityLabel("Retour aux résultats")
            Label(session.sessionName, systemImage: "stopwatch")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 12).frame(height: 44)
                .modifier(CircuitControlGlass(shape: Capsule()))
            Spacer(minLength: 0)
            Button {
                HomeHaptics.selection()
                seek(-circuitComparisonLeadIn)
                duel.toggle()
            } label: {
                Text("1 vs 1").font(.caption.bold())
                    .padding(.horizontal, 12).frame(height: 44)
                    .modifier(CircuitControlGlass(shape: Capsule()))
                    .overlay { Capsule().strokeBorder(.white.opacity(duel ? 0.4 : 0), lineWidth: 1) }
            }
            .accessibilityAddTraits(duel ? .isSelected : [])
            .disabled(availableTraces.count < 2)
            Button {
                HomeHaptics.navigation()
                showsDrivers = true
            } label: {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .modifier(CircuitControlGlass(shape: Circle()))
            }
            .accessibilityLabel("Filtrer les pilotes")
            .disabled(duel || availableTraces.isEmpty)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private var duelPickers: some View {
        let availableIDs = Set(availableTraces.map(\.id))
        let rankedDrivers = rows.filter { availableIDs.contains($0.id) }
        return HStack(spacing: 8) {
            duelDriverMenu("Pilote 1", colour: .cyan, drivers: rankedDrivers,
                           selection: $left, excluding: right)
            Text("VS")
                .font(.caption2.weight(.heavy))
                .foregroundStyle(.white.opacity(0.65))
                .accessibilityHidden(true)
            duelDriverMenu("Pilote 2", colour: .orange, drivers: rankedDrivers,
                           selection: $right, excluding: left)
        }
    }

    private func duelDriverMenu(_ title: LocalizedStringKey, colour: Color, drivers: [Archive.Row],
                                selection: Binding<Int?>, excluding otherDriver: Int?) -> some View {
        let current = drivers.first { $0.id == selection.wrappedValue }
        let name = current?.name ?? "Choisir un pilote"
        return Menu {
            ForEach(drivers.filter { $0.id != otherDriver }) { driver in
                Button {
                    guard selection.wrappedValue != driver.id else { return }
                    HomeHaptics.selection()
                    selection.wrappedValue = driver.id
                } label: {
                    let name = driver.position.map { "P\($0) · \(driver.name)" } ?? driver.name
                    if driver.id == current?.id {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Capsule()
                    .fill(colour)
                    .frame(width: 3, height: 18)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(title)
                        if let position = current?.position {
                            Text("· P\(position)").monospacedDigit()
                        }
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.65))
                    Text(name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.65))
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 34)
            .foregroundStyle(.white)
            .contentShape(RoundedRectangle(cornerRadius: 13))
            .modifier(CircuitControlGlass(shape: RoundedRectangle(cornerRadius: 13)))
        }
        .menuOrder(.fixed)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(name))
    }

    private func driverFilters(close: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Pilotes").font(.headline)
                Spacer()
                Button("Terminé") {
                    HomeHaptics.navigation()
                    close()
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            List {
                Button("Afficher tous les pilotes") {
                    guard !hidden.isEmpty else { return }
                    HomeHaptics.selection()
                    hidden.removeAll()
                }
                ForEach(availableTraces) { trace in
                    Toggle(trace.driver.name, isOn: Binding(
                        get: { !hidden.contains(trace.id) },
                        set: { isShown in
                            guard isShown == hidden.contains(trace.id) else { return }
                            HomeHaptics.selection()
                            if isShown { hidden.remove(trace.id) } else { hidden.insert(trace.id) }
                        }
                    ))
                    .tint(tint(trace))
                }
            }
            .scrollContentBackground(.hidden)
        }
    }

    private var map: some View {
        let option = CircuitSessionOption(
            session_key: session.sessionKey, session_name: session.sessionName,
            circuit_short_name: session.circuitShortName, circuit_key: session.circuitKey,
            location: session.location, country_name: session.countryName, meeting_key: session.meetingKey,
            date_start: session.dateStart, date_end: session.dateEnd, is_cancelled: nil
        )
        let input = CircuitLapComparison(
            year: session.year ?? Int(session.dateStart.prefix(4)) ?? 0,
            eventTitle: eventTitle, archiveURL: serverURL, session: option, laps: circuitLaps,
            visibleDrivers: Set(shown.map(\.id)), duelOrder: duel ? [left, right].compactMap { $0 } : [],
            cursor: cursor, duration: duration,
            playbackAnchor: playbackAnchor, playbackStartCursor: playbackStartCursor,
            duelPanelVisible: duel && !shown.isEmpty,
            seek: seek, togglePlayback: togglePlayback,
            onReady: { clocks in
                comparisonClocks = clocks
                guard let clocks, !clocks.isEmpty else {
                    playbackAnchor = nil
                    return
                }
                let available = availableTraces
                if !didApplyDefaultDrivers {
                    hidden = Set(available.dropFirst(5).map(\.id))
                    didApplyDefaultDrivers = true
                }
                if let left, clocks[left] == nil { self.left = nil }
                if let right, clocks[right] == nil { self.right = nil }
                if left == nil { left = available.first(where: { $0.id != right })?.id }
                if right == nil { right = available.first(where: { $0.id != left })?.id }
                if available.count < 2 { duel = false }
                startPlayback(at: -circuitComparisonLeadIn)
            }
        )
        return CircuitView()
            .environment(\.circuitLapComparison, input)
    }

    private func duelTelemetry(_ first: Archive.Trace, _ second: Archive.Trace) -> some View {
        let firstTiming = timing[first.id] ?? LapTiming()
        let secondTiming = timing[second.id] ?? LapTiming()
        let miniSectors = Set(firstTiming.miniSectors.keys).union(secondTiming.miniSectors.keys).sorted()
        let firstReading = duelReading(first)
        let secondReading = duelReading(second)
        let firstIsFaster = first.duration <= second.duration
        let fastest = firstIsFaster ? first : second
        return VStack(spacing: 4) {
            HStack(spacing: 12) {
                duelDriverHeader(first, reading: firstReading, mirrored: false)
                duelDriverHeader(second, reading: secondReading, mirrored: true)
            }
            duelMetricRow("Rapport") {
                CircuitTelemetryGearWheel(gear: firstReading?.nGear, showsLabel: false).frame(width: 72)
            } right: {
                CircuitTelemetryGearWheel(gear: secondReading?.nGear, showsLabel: false).frame(width: 72)
            }
            duelMetricRow("Gaz") {
                duelThrottle(firstReading?.throttle, mirrored: false)
            } right: {
                duelThrottle(secondReading?.throttle, mirrored: true)
            }
            telemetryChart([first, second])
            HStack(spacing: 2) {
                if miniSectors.isEmpty {
                    Capsule().fill(.white.opacity(0.15))
                } else {
                    ForEach(miniSectors, id: \.self) { key in
                        Capsule().fill(splitColour(firstTiming.miniSectors[key], secondTiming.miniSectors[key]))
                    }
                }
            }
            .frame(height: 5)
            .accessibilityLabel("Mini-secteurs · cyan à gauche, orange à droite")
            HStack(spacing: 2) {
                ForEach(1...3, id: \.self) { sector in
                    let firstSplit = firstTiming.sectors[sector]
                    let secondSplit = secondTiming.sectors[sector]
                    let delta = sectorDelta(firstSplit, secondSplit, firstIsFaster: firstIsFaster)
                    VStack(spacing: 2) {
                        Text(delta ?? "—")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(delta == nil ? .secondary : tint(fastest))
                        Capsule().fill(splitColour(firstSplit, secondSplit)).frame(height: 5)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Secteur \(sector), \(fastest.driver.name), \(delta ?? "delta indisponible")")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .modifier(CircuitControlGlass(shape: RoundedRectangle(cornerRadius: 18)))
    }

    private func duelReading(_ trace: Archive.Trace) -> Archive.Telemetry? {
        guard cursor <= trace.duration,
              let gpsTime = comparisonClocks?[trace.id]?.gpsTime(forReplay: cursor) else { return nil }
        return trace.telemetry(at: gpsTime)
    }

    private func duelDriverHeader(_ trace: Archive.Trace, reading: Archive.Telemetry?,
                                  mirrored: Bool) -> some View {
        let speed = reading?.speed.flatMap { $0.isFinite ? "\(Int($0)) km/h" : nil } ?? "— km/h"
        let reading = Text(speed).foregroundStyle(.secondary)
        let finishTime = Text(Archive.formatted(trace.duration))
        return VStack(alignment: mirrored ? .trailing : .leading, spacing: 1) {
            Text(trace.driver.name).font(.caption.bold()).foregroundStyle(tint(trace))
                .lineLimit(1).minimumScaleFactor(0.75)
            HStack(spacing: 6) {
                if mirrored, cursor >= trace.duration { finishTime }
                reading
                if !mirrored, cursor >= trace.duration { finishTime }
            }
            .font(.caption2.monospacedDigit())
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: mirrored ? .trailing : .leading)
    }

    private func duelMetricRow<Left: View, Right: View>(
        _ label: String, @ViewBuilder left: () -> Left, @ViewBuilder right: () -> Right
    ) -> some View {
        HStack(spacing: 6) {
            left().frame(maxWidth: .infinity)
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 44)
            right().frame(maxWidth: .infinity)
        }
    }

    private func duelThrottle(_ value: Double?, mirrored: Bool) -> some View {
        let throttle = value.flatMap { $0.isFinite ? min(100, max(0, $0)) : nil }
        let percentage = Text(throttle.map { "\(Int($0.rounded())) %" } ?? "—")
            .font(.caption2.monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: 40, alignment: mirrored ? .trailing : .leading)
        return HStack(spacing: 5) {
            if !mirrored { percentage }
            ProgressView(value: throttle ?? 0, total: 100)
                .tint(.green)
                .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                .opacity(throttle == nil ? 0.25 : 1)
                .accessibilityLabel("Gaz")
            if mirrored { percentage }
        }
    }

    private func telemetryChart(_ active: [Archive.Trace]) -> some View {
        let finished = duration > 0 && cursor >= duration
        let windowStart = cursor - 10
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Vitesse · km/h").font(.caption2.bold())
                Spacer()
                Text(finished ? "Tour complet" : "10 s")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            DuelChartExpansion(amount: finished ? 1 : 0) { amount in
                let start = windowStart * (1 - amount)
                let end = (windowStart + 10) * (1 - amount) + duration * amount
                duelSpeedPlot(active, start: start, end: end)
            }
            .animation(.easeInOut(duration: 0.42), value: finished)
            .frame(height: 52)
            .accessibilityLabel(finished ? "Vitesse des deux pilotes sur le tour complet"
                                         : "Vitesse des deux pilotes sur les dix dernières secondes")
        }
    }

    private struct DuelChartExpansion<Content: View>: View, Animatable {
        var amount: Double
        @ViewBuilder var content: (Double) -> Content

        var animatableData: Double {
            get { amount }
            set { amount = newValue }
        }

        var body: some View { content(amount) }
    }

    private func duelSpeedPlot(_ active: [Archive.Trace], start: Double, end: Double) -> some View {
        Canvas { context, size in
            let plot = CGRect(x: 28, y: 5, width: size.width - 29, height: size.height - 10)
            let span = end - start
            guard plot.width > 0, plot.height > 0, span > 0 else { return }

            func y(_ speed: Double) -> CGFloat {
                plot.maxY - plot.height * (speed / 400)
            }
            func x(_ time: Double) -> CGFloat {
                plot.minX + plot.width * (time - start) / span
            }

            for speed in stride(from: 0, through: 400, by: 100) {
                let level = y(Double(speed))
                let label: Text = Text(verbatim: String(speed)).font(.system(size: 8, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.65))
                context.draw(context.resolve(label), at: CGPoint(x: plot.minX - 4, y: level), anchor: .trailing)
                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: level))
                line.addLine(to: CGPoint(x: plot.maxX, y: level))
                context.stroke(line, with: .color(.white.opacity(0.16)), lineWidth: 1)
            }

            var chart = context
            chart.clip(to: Path(plot))
            for trace in active {
                guard let clock = comparisonClocks?[trace.id] else { continue }
                var path = Path()
                var previous: TimeInterval?
                let earliestTime = max(start - 1, -circuitComparisonLeadIn)
                let latestTime = min(cursor, trace.duration)
                for sample in trace.telemetry {
                    let time = clock.replayTime(forGPS: sample.time)
                    if time < earliestTime { continue }
                    if time > latestTime { break }
                    guard let speed = sample.value.speed, speed.isFinite else { previous = nil; continue }
                    let point = CGPoint(x: x(time), y: y(speed))
                    if let previous, time - previous < 1 { path.addLine(to: point) }
                    else { path.move(to: point) }
                    previous = time
                }
                chart.stroke(path, with: .color(tint(trace)), lineWidth: 1.5)
            }
        }
    }

    private func sectorDelta(_ first: Split?, _ second: Split?, firstIsFaster: Bool) -> String? {
        guard let first, let second, cursor >= max(first.completedAt, second.completedAt) else { return nil }
        let delta = firstIsFaster ? first.duration - second.duration : second.duration - first.duration
        if abs(delta) < 0.0005 { return "0.000 s" }
        return String(format: "%+.3f s", delta)
    }

    private func splitColour(_ first: Split?, _ second: Split?) -> Color {
        guard let first, let second, cursor >= max(first.completedAt, second.completedAt),
              abs(first.duration - second.duration) >= 0.001 else { return .white.opacity(0.15) }
        return first.duration < second.duration ? .cyan : .orange
    }

    private func tint(_ trace: Archive.Trace) -> Color {
        if duel { return trace.id == left ? .cyan : .orange }
        let text = trace.driver.teamColour?.trimmingCharacters(in: CharacterSet(charactersIn: "#")) ?? ""
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return .cyan }
        return Color(red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255,
                     blue: Double(value & 255) / 255)
    }

    private func startPlayback(at time: Double) {
        cursor = time
        playbackStartCursor = time
        playbackAnchor = Date()
    }

    private func togglePlayback() {
        HomeHaptics.selection()
        if let anchor = playbackAnchor {
            seek(playbackStartCursor + max(0, Date().timeIntervalSince(anchor)))
        } else {
            startPlayback(at: cursor >= duration ? -circuitComparisonLeadIn : cursor)
        }
    }

    private func seek(_ seconds: Double) {
        playbackAnchor = nil
        cursor = min(duration, max(-circuitComparisonLeadIn, seconds))
    }

    private func load() async {
        isLoading = true
        playbackAnchor = nil
        comparisonClocks = nil
        let archivedSession = session
        let server = serverURL
        async let miniSectors = Archive.segments(for: archivedSession, serverURL: server)
        var loaded: [Archive.Trace] = []
        for offset in stride(from: 0, to: rows.count, by: 4) {
            guard !Task.isCancelled else { return }
            let batch = rows[offset..<min(rows.count, offset + 4)]
            await withTaskGroup(of: Archive.Trace?.self) { group in
                for row in batch {
                    group.addTask { try? await Archive.trace(for: row, session: archivedSession, serverURL: server) }
                }
                for await trace in group {
                    if let trace { loaded.append(trace) }
                }
            }
        }
        guard !Task.isCancelled else { return }
        traces = loaded.sorted { $0.duration == $1.duration ? $0.id < $1.id : $0.duration < $1.duration }
        circuitLaps = traces.map { trace in
            CircuitLapComparison.Lap(driver: trace.id, code: trace.driver.code, colour: trace.driver.teamColour,
                duration: trace.duration, sectors: [trace.driver.best?.durationSector1, trace.driver.best?.durationSector2,
                                                     trace.driver.best?.durationSector3],
                speedSamples: trace.telemetry.compactMap { sample in
                    sample.value.speed.map { CircuitComparisonSpeedSample(time: sample.time, kilometresPerHour: $0) }
                }, rawSamples: trace.positions.map {
                    CircuitLocationSample(time: $0.time, x: Double($0.value.x), y: Double($0.value.y))
                })
        }
        left = traces.first?.id
        right = traces.dropFirst().first?.id
        isLoading = false

        let segments = await miniSectors
        guard !Task.isCancelled else { return }
        var timingByDriver: [Int: LapTiming] = [:]
        let byDriver = Dictionary(grouping: segments, by: \.driverNumber)
        for trace in loaded {
            guard let lap = trace.driver.best, let start = lap.dateStart.flatMap(Archive.date) else { continue }
            let events = (byDriver[trace.id] ?? []).filter { $0.lapNumber == lap.lapNumber }
            timingByDriver[trace.id] = Self.lapTiming(lap: lap, start: start, events: events)
        }
        timing = timingByDriver
    }

    private static func lapTiming(lap: Archive.Lap, start: Date, events: [Archive.Segment]) -> LapTiming {
        let official = [lap.durationSector1, lap.durationSector2, lap.durationSector3]
        var timing = LapTiming()
        var sectorStarts: [Int: TimeInterval] = [1: 0]
        for sector in 1...3 {
            let event = events.filter { $0.kind == "sector" && $0.sectorNumber == sector }
                .max(by: { $0.date < $1.date })
            guard let duration = official[sector - 1] ?? event?.sectorDuration,
                  duration.isFinite, duration > 0 else { continue }
            if let sectorStart = sectorStarts[sector] {
                let end = sectorStart + duration
                timing.sectors[sector] = Split(duration: duration, completedAt: min(end, lap.lapDuration ?? end))
                sectorStarts[sector + 1] = end
            } else if let event, let date = Archive.date(event.date) {
                let end = date.timeIntervalSince(start)
                guard end >= duration else { continue }
                timing.sectors[sector] = Split(duration: duration, completedAt: min(end, lap.lapDuration ?? end))
                sectorStarts[sector] = end - duration
                sectorStarts[sector + 1] = end
            }
        }

        var completions: [MiniSectorID: TimeInterval] = [:]
        for event in events where event.kind == "segment" && [2048, 2049, 2051].contains(event.status ?? 0) {
            guard let sector = event.sectorNumber, let index = event.segmentIndex,
                  let date = Archive.date(event.date) else { continue }
            let key = MiniSectorID(sector: sector, index: index)
            let time = date.timeIntervalSince(start)
            guard time > 0, time <= (lap.lapDuration ?? .infinity) + 0.8 else { continue }
            completions[key] = min(completions[key] ?? .infinity, time)
        }
        for (id, end) in completions {
            let begin = id.index == 0 ? sectorStarts[id.sector]
                : completions[MiniSectorID(sector: id.sector, index: id.index - 1)]
            guard let begin, end > begin else { continue }
            timing.miniSectors[id] = Split(duration: end - begin, completedAt: min(end, lap.lapDuration ?? end))
        }
        return timing
    }
}
