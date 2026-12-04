//
//  PredictionsHub.swift
//  Formulive
//
//  Racine du jeu : connexion factice, hub (cartes), composants partagés et commandes debug.
//

import SwiftUI

enum PRoute: Hashable {
    case gp, season, groups, profile, ranking, player(String), group(String), account
}

// MARK: - Navigation

private struct PPushKey: EnvironmentKey { static let defaultValue: (@Sendable @MainActor (PRoute) -> Void)? = nil }
private struct PPopKey: EnvironmentKey { static let defaultValue: (@Sendable @MainActor () -> Void)? = nil }

extension EnvironmentValues {
    /// Écran intérieur du Duo : la navigation est maison (pas de NavigationStack) pour que le menu reste toujours visible.
    var pPush: (@Sendable @MainActor (PRoute) -> Void)? {
        get { self[PPushKey.self] }
        set { self[PPushKey.self] = newValue }
    }
    var pPop: (@Sendable @MainActor () -> Void)? {
        get { self[PPopKey.self] }
        set { self[PPopKey.self] = newValue }
    }
}

/// Lien vers une page du jeu : NavigationLink partout, sauf sur l'écran intérieur du Duo (navigation maison).
struct PLink<Label: View>: View {
    @Environment(\.pPush) private var push
    let value: PRoute
    @ViewBuilder let label: () -> Label
    var body: some View {
        if let push {
            Button(action: { push(value) }, label: label)
        } else {
            NavigationLink(value: value, label: label)
        }
    }
}

struct PredictionsView: View {
    @State private var store = PredictionsStore.shared
    @Environment(\.appIsInnerScreen) private var inner
    @Environment(\.appMenuInset) private var menuInset
    @State private var path: [PRoute] = []

    var body: some View {
        ZStack {
            PredictionsBackground(tint: Color(pxHex: store.state.helmet.shell))
            if !store.state.signedIn {
                PSignInView()
            } else if store.state.needsUsername {
                PUsernameView()
            } else if inner {
                innerStack
            } else {
                NavigationStack {
                    PHubView()
                        .navigationDestination(for: PRoute.self) { destination($0) }
                }
                .toolbarBackground(.hidden, for: .navigationBar)
            }
        }
        .environment(store)
        .environment(\.colorScheme, .dark)
        .tint(PPalette.good)
        .task { await store.refresh() }
    }

    /// Les pages poussées ne reçoivent pas l'environnement du parent : on le répète.
    private func destination(_ route: PRoute) -> some View {
        Group {
            switch route {
            case .gp: PGPView()
            case .season: PSeasonView()
            case .groups: PGroupsView()
            case .profile: PProfileView()
            case .ranking: PRankingView()
            case .player(let id): PPlayerView(id: id)
            case .group(let id): PGroupDetailView(id: id)
            case .account: PAccountSettingsView()
            }
        }
        .environment(store)
        .environment(\.appIsInnerScreen, inner)
        .environment(\.appMenuInset, menuInset)
        .background(PredictionsBackground(tint: Color(pxHex: store.state.helmet.shell)))
    }

    /// Duo ouvert : la page courante remplace la précédente sur place. Le menu (barre du NavigationStack parent) reste donc affiché.
    private var innerStack: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let route = path.last { destination(route) } else { PHubView() }
            }
            .id(path)
            .transition(.opacity)
            if !path.isEmpty {
                Button { path.removeLast() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold))
                        .frame(width: 48, height: 48).glassEffect(.regular.interactive(), in: .circle)
                }
                .buttonStyle(.plain).accessibilityLabel("Back")
                .frame(maxWidth: .infinity, alignment: menuInset.leading > 0 ? .leading : .trailing)
                .padding(menuInset.leading > 0 ? .leading : .trailing, max(0, max(menuInset.leading, menuInset.trailing) - 60))
                .padding(.top, 124)
                // Dans la colonne du menu, sous l'horloge, comme le bouton retour du système.
                .ignoresSafeArea(.container, edges: .horizontal)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: path)
        .environment(\.pPush) { path.append($0) }
        .environment(\.pPop) { _ = path.popLast() }
    }
}

// MARK: - Composants partagés

struct PHelmetAvatar: View {
    let helmet: PHelmet
    var size: CGFloat = 56
    var body: some View {
        PHelmetView(helmet: helmet).frame(width: size, height: size * 70 / 72)
    }
}

struct PCountdown: View {
    let date: Date
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let s = max(0, Int(date.timeIntervalSinceNow))
            if s == 0 {
                Text("LOCKED").foregroundStyle(PPalette.warn)
            } else {
                Text(verbatim: s >= 86400 ? String(format: "%dd %02d:%02d:%02d", s / 86400, s % 86400 / 3600, s % 3600 / 60, s % 60)
                     : String(format: "%02d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60))
            }
        }
        .font(.px(15)).monospacedDigit()
    }
}

struct PDriverTag: View {
    let id: String
    var risky = false
    var body: some View {
        HStack(spacing: 6) {
            Rectangle().fill(Color(pxHex: PRoster.teamHex(forDriver: id))).frame(width: 5, height: 20)
            Text(verbatim: PRoster.driver(id)?.code ?? id.uppercased()).font(.px(14))
            if risky { PBadge(text: "×2", tint: .purple) }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Color.white.opacity(0.1), in: PixelShape(notch: 3))
    }
}

struct PPickItem: Identifiable {
    let id: String, code: String, name: String, hex: String
    static let drivers = PRoster.drivers.map {
        PPickItem(id: $0.id, code: $0.code, name: $0.name, hex: PRoster.teamHex(forDriver: $0.id))
    }
    static let teams = PRoster.teams.map(\.id).compactMap { PRoster.team($0) }.map {
        PPickItem(id: $0.id, code: String($0.name.prefix(3)).uppercased(), name: $0.name, hex: $0.hex)
    }
}

/// Bord violet brillant du pilote « risqué » (×2) : un reflet tourne autour de la carte.
struct PShinyEdge: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let angle = (ctx.date.timeIntervalSinceReferenceDate * 120).truncatingRemainder(dividingBy: 360)
            PixelShape(notch: 3)
                .stroke(AngularGradient(colors: [.purple, .pink, .white, .purple, .indigo, .purple], center: .center, angle: .degrees(angle)), lineWidth: 3)
                .shadow(color: .purple.opacity(0.8), radius: 5)
        }
    }
}

/// Sélecteur de classement ordonné (P1, P2, P3…) ou de choix unique (validé au toucher).
/// Toucher un pilote déjà placé propose de changer sa place ou de le retirer.
struct PPickSheet: View {
    let title: LocalizedStringKey
    let items: [PPickItem]
    var minCount = 1
    var maxCount = 1
    var riskyID: String?
    let onSave: ([String]) -> Void
    @State private var selection: [String]
    @State private var managing: String?
    @Environment(\.dismiss) private var dismiss

    init(title: LocalizedStringKey, items: [PPickItem], current: [String], minCount: Int = 1, maxCount: Int = 1,
         riskyID: String? = nil, onSave: @escaping ([String]) -> Void) {
        self.title = title; self.items = items; self.minCount = minCount; self.maxCount = maxCount
        self.riskyID = riskyID; self.onSave = onSave
        _selection = State(initialValue: current)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if maxCount > 1 { summary }
                    if riskyID != nil {
                        Label("Purple edge: this driver counts double if you place him exactly.", systemImage: "sparkles")
                            .font(.px(11, .regular)).foregroundStyle(.purple)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                        ForEach(items) { item in card(item) }
                    }
                }
                .padding(16)
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if maxCount > 1 {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { onSave(selection); dismiss() }.disabled(selection.count < minCount)
                    }
                }
            }
            .background(PredictionsBackground(tint: .indigo))
            .confirmationDialog(managing.flatMap { PRoster.driver($0)?.name } ?? "",
                                isPresented: Binding(get: { managing != nil }, set: { if !$0 { managing = nil } }),
                                titleVisibility: .visible, presenting: managing) { id in
                ForEach(selection.indices, id: \.self) { j in
                    if selection[j] != id { Button("Move to P\(j + 1)") { move(id, to: j) } }
                }
                Button("Remove", role: .destructive) { selection.removeAll { $0 == id } }
                Button("Cancel", role: .cancel) {}
            } message: { id in
                Text("Currently P\((selection.firstIndex(of: id) ?? 0) + 1)")
            }
        }
        .environment(\.colorScheme, .dark)
        .presentationDetents([.large])
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(selection.count) selected · minimum \(minCount)")
                .font(.px(12)).foregroundStyle(selection.count >= minCount ? PPalette.good : PPalette.warn)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(selection.enumerated()), id: \.element) { i, id in
                        HStack(spacing: 3) {
                            Text(verbatim: "P\(i + 1)").font(.px(10)).foregroundStyle(PPalette.dim)
                            PDriverTag(id: id, risky: id == riskyID)
                        }
                    }
                    if selection.isEmpty { Text("Tap drivers in finishing order").font(.px(12, .regular)).foregroundStyle(PPalette.dim) }
                }
            }
        }.pCard()
    }

    private func card(_ item: PPickItem) -> some View {
        let index = selection.firstIndex(of: item.id)
        let risky = item.id == riskyID
        return Button { tap(item) } label: {
            HStack(spacing: 8) {
                Rectangle().fill(Color(pxHex: item.hex)).frame(width: 6, height: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.code).font(.px(15))
                    Text(verbatim: item.name).font(.px(10, .regular)).lineLimit(1).foregroundStyle(PPalette.dim)
                }
                Spacer(minLength: 0)
                if risky { PBadge(text: "×2", tint: .purple) }
                if let index, maxCount > 1 { Text(verbatim: "P\(index + 1)").font(.px(13)).foregroundStyle(PPalette.good) }
            }
            .padding(8).frame(minHeight: 48)
            .background(index != nil ? PPalette.good.opacity(0.22) : Color.white.opacity(0.07), in: PixelShape(notch: 3))
            .overlay {
                if risky { PShinyEdge() } else { PixelShape(notch: 3).stroke(index != nil ? PPalette.good : PPalette.edge, lineWidth: 2) }
            }
        }
        .buttonStyle(.plain)
    }

    private func tap(_ item: PPickItem) {
        if maxCount == 1 { onSave([item.id]); dismiss(); return }
        if selection.contains(item.id) { managing = item.id } else if selection.count < maxCount { selection.append(item.id) }
    }
    private func move(_ id: String, to j: Int) {
        guard let i = selection.firstIndex(of: id) else { return }
        selection.remove(at: i)
        selection.insert(id, at: min(j, selection.count))
    }
}

// MARK: - Hub

struct PHubView: View {
    @Environment(PredictionsStore.self) private var store
    @Environment(\.appIsInnerScreen) private var inner
    @Environment(\.appMenuInset) private var menuInset

    var body: some View {
        Group {
            if inner {
                GeometryReader { geo in
                    wideLayout(height: geo.size.height - 24)
                        .padding(.horizontal, 16).padding(.vertical, 12)

                }
            } else {
                ScrollView {
                    narrowLayout.padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
    }

    private var narrowLayout: some View {
        VStack(spacing: 14) {
            header
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 14, alignment: .top)], spacing: 14) {
                gpCard
                seasonCard
                groupsCard
                rankingCard
            }
        }
        .frame(maxWidth: 860)
    }

    /// Hauteur estimée d'une ligne de classement (police pixel + marges).
    private static let rankRowHeight: CGFloat = 40
    /// Titre de carte + marges intérieures.
    private static let cardChrome: CGFloat = 66

    /// Écran intérieur du Duo, sans défilement : à gauche profil, Grand Prix, saison et groupes se partagent toute la hauteur ;
    /// à droite le classement général s'adapte à la place que laisse le classement amis et favoris.
    private func wideLayout(height: CGFloat) -> some View {
        let all = store.ranking
        var friends = all.filter { store.isFriend($0.id) || store.isFavorite($0.id) || $0.isMe }
        let maxFriends = max(1, Int((height * 0.45 - Self.cardChrome) / Self.rankRowHeight))
        if friends.count > maxFriends {
            // Le joueur reste affiché même quand la liste est tronquée.
            let me = friends.first { $0.isMe }
            friends = Array(friends.filter { !$0.isMe }.prefix(maxFriends - 1)) + (me.map { [$0] } ?? [])
            friends.sort { a, b in (all.firstIndex { $0.id == a.id } ?? 0) < (all.firstIndex { $0.id == b.id } ?? 0) }
        }
        let friendsHeight = Self.cardChrome + Self.rankRowHeight * CGFloat(friends.count)
        let globalRows = max(4, Int((height - friendsHeight - 14 - Self.cardChrome) / Self.rankRowHeight))
        return HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 14) {
                header
                gpCard
                seasonCard
                groupsCard
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 14) {
                rankingCard(budget: globalRows)
                friendsRankingCard(rows: friends)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: height)
    }

    private var stretch: Alignment? { inner ? .topLeading : nil }

    private var header: some View {
        PLink(value: PRoute.profile) {
            HStack(spacing: 12) {
                PHelmetAvatar(helmet: store.state.helmet, size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: store.state.username).font(.px(20))
                    Text("\(store.state.stats?.racesPlayed ?? 0) races played").font(.px(12, .regular)).foregroundStyle(PPalette.dim)
                }
                Spacer()
                PixelInvaderIcon().frame(width: 36, height: 26).foregroundStyle(PPalette.good)
            }
            .pCard(stretch: inner ? .leading : nil)
        }
        .buttonStyle(.plain)
    }

    private var gpCard: some View {
        PLink(value: PRoute.gp) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    PTitle("Next Grand Prix")
                    Spacer()
                    if store.weekend?.sprint == true { PBadge(text: "SPRINT", tint: .orange) }
                }
                if let w = store.weekend {
                    Text(verbatim: "\(w.flag) \(w.name)".trimmingCharacters(in: .whitespaces)).font(.px(20))
                } else {
                    Text(store.isLoading ? "Loading…" : "No Grand Prix available.").font(.px(14, .regular)).foregroundStyle(PPalette.dim)
                }
                if store.weekend != nil {
                    HStack {
                        Text(store.hasResult ? "Results are in" : (store.isLocked ? "Predictions locked" : "Locks in"))
                            .font(.px(12, .regular)).foregroundStyle(PPalette.dim)
                        if !store.isLocked { PCountdown(date: store.lockDate) }
                    }
                }
                if store.weekend == nil {
                    EmptyView()
                } else if store.isValidated {
                    Label("Picks validated", systemImage: "lock.fill").font(.px(12)).foregroundStyle(PPalette.good)
                } else {
                    ProgressView(value: Double(store.completeCount), total: Double(max(store.questions.count, 1))).tint(PPalette.good)
                    Text("\(store.completeCount)/\(store.questions.count) questions answered").font(.px(11, .regular)).foregroundStyle(PPalette.dim)
                }
                if let r = store.state.result { Text("You scored \(r.totalText) pts").font(.px(14)).foregroundStyle(PPalette.good) }
            }
            .pCard(tint: PPalette.good.opacity(0.7), stretch: stretch)
        }
        .buttonStyle(.plain)
    }

    private var seasonCard: some View {
        PLink(value: PRoute.season) {
            VStack(alignment: .leading, spacing: 10) {
                HStack { PTitle("Season"); Spacer(); PBadge(text: "PROJECTED", tint: PPalette.dim) }
                if !store.seasonLive { PSoonText() }
                else if store.state.seasonProjection == nil { Text("Pick your season answers.").font(.px(13, .regular)) }
                else { Text("\(store.seasonShare * 100, specifier: "%.0f")% of max").font(.px(20)) }
                if store.seasonLive {
                    HStack(spacing: 6) {
                        ForEach(PSeasonQ.allCases) { q in
                            VStack(spacing: 2) {
                                Image(systemName: q.symbol).font(.system(size: 13))
                                Text(verbatim: String(format: "×%.2f", store.multiplier(q))).font(.px(9))
                            }.frame(maxWidth: .infinity)
                        }
                    }.foregroundStyle(PPalette.warn)
                    Text("Multipliers grow while your picks stay unchanged.").font(.px(11, .regular)).foregroundStyle(PPalette.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .pCard(stretch: stretch)
        }
        .buttonStyle(.plain)
    }

    private var groupsCard: some View {
        PLink(value: PRoute.groups) {
            VStack(alignment: .leading, spacing: 10) {
                PTitle("Private groups")
                if store.state.groupList.isEmpty {
                    Text("No group yet. Tap to create one or join with a code.").font(.px(12, .regular)).foregroundStyle(PPalette.dim)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(store.state.groupList.prefix(3)) { g in
                        HStack {
                            Text(verbatim: g.name).font(.px(14))
                            Spacer()
                            Text(verbatim: "\(g.memberCount)/\(g.maxMembers)").font(.px(12)).foregroundStyle(PPalette.dim)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .pCard(stretch: stretch)
        }
        .buttonStyle(.plain)
    }

    /// Classement restreint aux amis et aux favoris (toi compris), dans l'ordre du classement général.
    private func friendsRankingCard(rows: [PRankRow]) -> some View {
        PLink(value: PRoute.ranking) {
            VStack(alignment: .leading, spacing: 8) {
                PTitle("Friends & favourites")
                if rows.isEmpty { PEmptyText("Add friends or favourites to see them here.") } else { PRankList(rows: rows, around: rows.count) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .pCard(stretch: .topLeading)
        }
        .buttonStyle(.plain)
    }

    private func rankingCard(budget: Int) -> some View {
        PLink(value: PRoute.ranking) {
            VStack(alignment: .leading, spacing: 8) {
                PTitle("Global ranking")
                if store.ranking.isEmpty { PEmptyText("No player ranked yet.") } else { PRankList(rows: store.ranking, around: 0, budget: budget) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .pCard(stretch: .topLeading)
        }
        .buttonStyle(.plain)
    }

    private var rankingCard: some View {
        PLink(value: PRoute.ranking) {
            VStack(alignment: .leading, spacing: 8) {
                PTitle("Global ranking")
                if store.ranking.isEmpty { PEmptyText("No player ranked yet.") } else { PRankList(rows: store.ranking, around: 0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .pCard()
        }
        .buttonStyle(.plain)
    }
}

/// Texte des écrans dont les routes du serveur ne sont pas encore en ligne.
struct PEmptyText: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    var body: some View { Text(text).font(.px(12, .regular)).foregroundStyle(PPalette.dim) }
}

struct PSoonText: View {
    var body: some View { Text("Not available yet.").font(.px(12, .regular)).foregroundStyle(PPalette.dim) }
}

/// Réglages > Debug : force l'état du week-end courant sur la préproduction (pour tous les appareils de débogage), puis relit le serveur.
struct PDebugActions: View {
    private let store = PredictionsStore.shared
    var body: some View {
        #if DEBUG
        ForEach(["open", "locked", "scored"], id: \.self) { state in
            Button("Prédictions : week-end « \(state) » (serveur)") {
                Task {
                    guard let round = store.state.weekend?.round else { return }
                    do { try await store.client.debugWeekendState(round: round, state: state) } catch { store.message = PredictionsStore.describe(error) }
                    await store.loadWeekend()
                }
            }
        }
        Button("Prédictions : week-end selon l'horloge (serveur)") {
            Task {
                guard let round = store.state.weekend?.round else { return }
                do { try await store.client.debugWeekendState(round: round, state: nil) } catch { store.message = PredictionsStore.describe(error) }
                await store.loadWeekend()
            }
        }
        Button("Prédictions : relire le serveur") { Task { await store.refresh() } }
        Button("Prédictions : se déconnecter", role: .destructive) { store.signOut() }
        #endif
    }
}
