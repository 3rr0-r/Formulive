import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeDriverDirectory: View {
    typealias Driver = HomeDriverArchive.Driver
    @AppStorage(HomeFavorites.driverIDKey) private var favouriteDriverID = ""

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
    @Environment(\.appIsInnerScreen) private var inner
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
            .background { Rectangle().fill(.clear).glassEffect(.regular, in: Rectangle()).overlay(Color.black.opacity(0.3)).ignoresSafeArea() } // liste : verre flou sur l'accueil ; les fiches individuelles restent noires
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
        .background { Rectangle().fill(.clear).glassEffect(.regular, in: Rectangle()).overlay(Color.black.opacity(0.3)).ignoresSafeArea() } // liste : verre flou sur l'accueil ; les fiches individuelles restent noires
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
            .scrollTargetBehavior(HomeDriverListSnap(count: input.isEmpty && !historical && !inner ? drivers.count : 0, gap: input.isEmpty && !historical ? favouriteGap(drivers) : 0))
            .onChange(of: input) { scrollPosition = 0 }
            .onScrollGeometryChange(for: CGFloat.self) {
                HomeCircuitListSnap.position($0.contentOffset.y + $0.contentInsets.top, gap: favouriteGap(drivers))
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

    private func championshipList(_ drivers: [Driver], archive: HomeDriverArchive, year: Int, height: CGFloat) -> AnyView {
        let position = min(max(0, scrollPosition), CGFloat(max(0, drivers.count - 1)))
        let gap = favouriteGap(drivers)
        if inner {
            // Écran intérieur du Duo : grille de cartes pleines plutôt qu'une colonne étirée.
            return AnyView(LazyVGrid(columns: HomeInnerGrid.columns, spacing: HomeInnerGrid.spacing) {
                ForEach(drivers) { driver in
                    let rank = rank(driver, year: year).map { "P\($0)" }
                        ?? driver.seasons.first { $0.year == year }?.positionText ?? "—"
                    cardLink(driver, archive: archive, subtitle: driver.nationality,
                             teams: constructors(driver, year: year), badge: rank, emphasis: 1, initialYear: selectedYear)
                        .opacity(rowsVisible || reduceMotion ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.33), value: rowsVisible)
                }
            }
            .padding(.bottom, 12))
        }
        return AnyView(LazyVStack(spacing: HomeDriverListSnap.cardSpacing) {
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
                    .padding(.bottom, index == 0 ? gap : 0)
            }
        }
        .padding(.bottom, max(12, height - HomeDriverListSnap.cardHeight(emphasis: 1))))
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
        var order = archive.drivers.filter { driver in
            if selectedYear == nil { return active.contains(driver.id) }
            return driver.seasons.contains { $0.year == year && $0.totalRaceStarts > 0 }
        }.sorted {
            let left = rank($0, year: year) ?? Int.max
            let right = rank($1, year: year) ?? Int.max
            if left != right { return left < right }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        // Le pilote favori passe en tête de la liste.
        if !favouriteDriverID.isEmpty, let i = order.firstIndex(where: { $0.id == favouriteDriverID }), i > 0 {
            order.insert(order.remove(at: i), at: 0)
        }
        return order
    }

    /// Espace sous le favori, quand il ouvre la liste.
    private func favouriteGap(_ drivers: [Driver]) -> CGFloat {
        drivers.count > 1 && drivers.first?.id == favouriteDriverID && !favouriteDriverID.isEmpty ? 18 : 0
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
                liveRanks = Dictionary(lastWins: ranks)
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

struct HomeDirectorySearchLayout: DynamicProperty {
    @Environment(\.appBottomMenuTrailingSpace) var trailing
    @Environment(\.appBottomControlsOffset) private var controlsOffset

    var bottomPadding: CGFloat {
        guard trailing > 8 else { return 6 }
        let menuRadius = (trailing - 8) / 2
        return 16 + menuRadius - controlsOffset - 22
    }
}
