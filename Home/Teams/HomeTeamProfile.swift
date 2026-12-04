import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeTeamProfile: View {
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
        .homeProfileBackground(glow(in: year))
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

    @AppStorage(HomeFavorites.teamNameKey) private var favouriteTeamName = ""
    @AppStorage(HomeFavorites.teamColourKey) private var favouriteTeamHex = ""
    private func clearFavouriteTeam() { favouriteTeamName = ""; favouriteTeamHex = "" }
    private func setFavouriteTeam() {
        favouriteTeamName = team.name; favouriteTeamHex = HomeFavorites.hex(colour(of: team, in: team.lastYear))
    }

    private var teamDashboardControls: some View {
        HStack(spacing: 5) {
            if !isEngine, draft == nil {
                HomeFavoriteStar(isOn: HomeFavorites.sameTeam(favouriteTeamName, team.name),
                                 otherName: HomeFavorites.sameTeam(favouriteTeamName, team.name) ? "" : favouriteTeamName,
                                 set: setFavouriteTeam, clear: clearFavouriteTeam)
            }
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
            let byID = Dictionary(lastWins: races.map { ($0.id, $0) })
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
                .lineLimit(2).minimumScaleFactor(0.7)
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
        let events = Dictionary(lastWins: calendar.map { ($0.id, $0) })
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
