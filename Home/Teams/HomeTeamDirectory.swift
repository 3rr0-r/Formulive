import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeTeamCard: View {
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

struct HomeTeamDirectory: View {
    @AppStorage(HomeFavorites.teamNameKey) private var favouriteTeamName = ""
    let serverURL: URL
    var isEngineDirectory = false
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @FocusState private var searching: Bool
    private var searchLayout = HomeDirectorySearchLayout()
    @State private var teamArchive: HomeTeamArchive?
    @Environment(\.appIsInnerScreen) private var inner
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
        .background { Rectangle().fill(.clear).glassEffect(.regular, in: Rectangle()).overlay(Color.black.opacity(0.3)).ignoresSafeArea() } // liste : verre flou sur l'accueil ; les fiches individuelles restent noires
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
        var matches = archive.teams.filter { team in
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
        // L'écurie favorite ouvre la liste, avec un espace sous elle.
        var gap: CGFloat = 0
        if !isEngineDirectory, category == nil, text.isEmpty, !historical, !favouriteTeamName.isEmpty,
           let i = matches.firstIndex(where: { HomeFavorites.sameTeam($0.name, favouriteTeamName) }) {
            matches.insert(matches.remove(at: i), at: 0)
            gap = matches.count > 1 ? 18 : 0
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
                    // Écran intérieur du Duo : grille de cartes pleines plutôt qu'une colonne étirée.
                    let columns = inner ? HomeInnerGrid.columns : [GridItem(.flexible())]
                    LazyVGrid(columns: columns, spacing: inner ? HomeInnerGrid.spacing : HomeDriverListSnap.cardSpacing) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            let emphasis = inner ? 1 : HomeDriverListSnap.emphasis(for: index, at: position)
                            directoryRow(row, archive: archive, year: listYear, selectedYear: effectiveYear,
                                         showPeriod: historical || searchesAll || category != nil,
                                         showsRank: !historical && category == nil, inCategory: category != nil,
                                         emphasis: emphasis)
                                .buttonStyle(HomePressStyle())
                                .modifier(fade)
                                .opacity(Double(0.80 + 0.20 * emphasis))
                                .padding(.bottom, index == 0 && !inner ? gap : 0)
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
            .scrollTargetBehavior(HomeDriverListSnap(count: inner ? 0 : rows.count, gap: gap))
            .onScrollGeometryChange(for: CGFloat.self) {
                HomeCircuitListSnap.position($0.contentOffset.y + $0.contentInsets.top, gap: gap)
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
        let eventsByID = Dictionary(lastWins: events.map { ($0.id, $0) })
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
