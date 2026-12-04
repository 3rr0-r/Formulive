import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeDriverProfile: View {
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

    @AppStorage(HomeFavorites.driverIDKey) private var favouriteDriverID = ""
    @AppStorage(HomeFavorites.driverNameKey) private var favouriteDriverName = ""
    @AppStorage(HomeFavorites.driverColourKey) private var favouriteDriverHex = ""

    /// Couleur de la dernière écurie du pilote (aussi pour un pilote à la retraite).
    private var lastTeamColour: Color {
        guard let id = careerSeasons.max(by: { $0.year < $1.year })?.constructors.last else { return .gray }
        return homeConstructorColour(id, media: media)
    }
    private func clearFavouriteDriver() { favouriteDriverID = ""; favouriteDriverName = ""; favouriteDriverHex = "" }
    private func setFavouriteDriver() {
        favouriteDriverID = driver.id; favouriteDriverName = driver.fullName; favouriteDriverHex = HomeFavorites.hex(lastTeamColour)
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
        .homeProfileBackground(statGlow)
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
            let dateByEvent = Dictionary(lastWins: archive.events.map { ($0.id, $0.date) })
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
        let yearByEvent = Dictionary(lastWins: archive.events.map { ($0.id, $0.year) })
        var startsByTeam: [Int: [String: Int]] = [:]
        for entry in entries {
            guard let year = yearByEvent[entry.raceId] else { continue }
            let teams = Set((entry.sessions[.race] ?? []).compactMap(\.constructorId))
            for team in teams { startsByTeam[year, default: [:]][team, default: 0] += 1 }
        }
        return Dictionary(lastWins: careerSeasons.map { season in
            let counts = startsByTeam[season.year] ?? [:]
            let team = season.constructors.max { counts[$0, default: 0] < counts[$1, default: 0] }
            return (season.year, pointsColour(team))
        })
    }

    private func racePoints(_ season: HomeDriverArchive.Season, entries: [HomeDriverArchive.Participation])
        -> [HomeDriverPointsChart.Point] {
        let byEvent = Dictionary(lastWins: entries.map { ($0.raceId, $0) })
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
            HomeFavoriteStar(isOn: favouriteDriverID == driver.id, otherName: favouriteDriverID == driver.id ? "" : favouriteDriverName,
                             set: setFavouriteDriver, clear: clearFavouriteDriver)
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
            let byYear = Dictionary(lastWins: candidate.seasons.filter { $0.totalRaceStarts > 0 }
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
        return Dictionary(lastWins: (results ?? []).map { ($0.raceId, $0) })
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
        let participation = Dictionary(lastWins: entries.map { ($0.raceId, $0) })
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
            let byEvent = Dictionary(lastWins: entries.map { ($0.raceId, $0) })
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
        let yearByRace = Dictionary(lastWins: archive.events.map { ($0.id, $0.year) })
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
