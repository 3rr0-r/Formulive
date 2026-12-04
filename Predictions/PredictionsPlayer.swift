//
//  PredictionsPlayer.swift
//  Formulive
//
//  Fiche d'un joueur (soi-même ou un autre) : statistiques, badges, évolution, choix de saison et de chaque
//  Grand Prix. Les multiplicateurs restent privés. Plus : changement de pseudo (filtre de mots interdits,
//  14 jours entre deux changements), amis et favoris.
//

import SwiftUI

// MARK: - Pseudo

nonisolated enum PNameError: Equatable, Sendable {
    case length, characters, banned, taken, tooSoon, network
    var message: LocalizedStringKey {
        switch self {
        case .length: "3 to 16 characters."
        case .characters: "Letters, digits and underscores only."
        case .banned: "This name is not allowed."
        case .taken: "This name is already taken."
        case .tooSoon: "You changed your name recently."
        case .network: "Could not reach the server."
        }
    }
}

/// Contrôle de forme avant l'envoi (3 à 16 caractères, lettres, chiffres, tirets bas) ; la liste de mots interdits et l'unicité sont jugées par le serveur (409).
nonisolated enum PNameFilter {
    // shortcut: sous-chaînes simples (peut bloquer un nom légitime qui les contient), à remplacer par une liste serveur plus fine.
    static let banned = ["fuck", "shit", "bitch", "cunt", "dick", "pussy", "whore", "slut", "nazi", "hitler", "rape", "porn",
                         "nigg", "fagg", "retard", "kkk", "isis", "jihad", "admin", "moderator", "formulive", "support"]

    /// Minuscules, chiffres et symboles usuels remplacés par la lettre qu'ils imitent, tirets bas retirés.
    static func normalize(_ s: String) -> String {
        let map: [Character: Character] = ["0": "o", "1": "i", "3": "e", "4": "a", "5": "s", "7": "t", "@": "a", "$": "s"]
        return String(s.lowercased().compactMap { $0 == "_" ? nil : (map[$0] ?? $0) })
    }
    static func check(_ name: String) -> PNameError? {
        guard (3...16).contains(name.count) else { return .length }
        guard name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else { return .characters }
        let n = normalize(name)
        if banned.contains(where: n.contains) { return .banned }
        return nil
    }
}

struct PRenameSheet: View {
    @Environment(PredictionsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var error: PNameError?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PTitle("Change your name")
            TextField("Username", text: $name).font(.px(16)).autocorrectionDisabled().textInputAutocapitalization(.never).pCard()
            if let error { Text(error.message).font(.px(12)).foregroundStyle(.red) }
            if let next = store.nextRename, !store.canRename {
                Text("Next change available on \(next.formatted(date: .abbreviated, time: .omitted)).").font(.px(12, .regular)).foregroundStyle(PPalette.warn)
            } else {
                Text("You can change your name once every 14 days.").font(.px(12, .regular)).foregroundStyle(PPalette.dim)
            }
            Button {
                Task { if let e = await store.rename(name) { error = e } else { dismiss() } }
            } label: { Text("Save").frame(maxWidth: .infinity) }
                .buttonStyle(PButtonStyle()).disabled(!store.canRename).opacity(store.canRename ? 1 : 0.4)
            Spacer()
        }
        .padding(20)
        .background(PredictionsBackground(tint: Color(pxHex: store.state.helmet.shell)))
        .onAppear { name = store.state.username }
        .presentationDetents([.medium])
    }
}

// MARK: - Données d'un joueur

nonisolated struct PRound: Identifiable, Sendable {
    let round: Int, score: Int, max: Int
    var perfect = false
    let finish: [String], grid: [String], fastestLap: String?
    var id: Int { round }
    var pct: Double { max == 0 ? 0 : Double(score) / Double(max) }
}

nonisolated struct PBadgeDef: Identifiable, Sendable {
    let id: String, title: LocalizedStringKey, detail: LocalizedStringKey, symbol: String, unlocked: Bool
}

nonisolated struct PPlayerData: Sendable {
    let member: PMember
    let isMe: Bool
    let rank: Int?
    let rounds: [PRound]
    let season: [(PSeasonQ, [String])]
    let bestStreak: Int
    let friendCount: Int, ownsGroup: Bool

    var played: Int { rounds.count }
    var best: Int? { rounds.map(\.score).max() }
    var average: Double { rounds.isEmpty ? 0 : rounds.map(\.pct).reduce(0, +) / Double(rounds.count) }
    /// Part des Grands Prix où le vainqueur (ou la pole) annoncé était le bon : calculée par le serveur.
    let winRate: Double, poleRate: Double
    /// Identifiants des badges obtenus (liste du serveur).
    let earnedBadges: Set<String>
    var badges: [PBadgeDef] {
        [
            .init(id: "rookie", title: "Rookie", detail: "Play your first Grand Prix", symbol: "flag.fill", unlocked: earnedBadges.contains("rookie")),
            .init(id: "regular", title: "Regular", detail: "Play 5 Grands Prix", symbol: "calendar", unlocked: earnedBadges.contains("regular")),
            .init(id: "veteran", title: "Veteran", detail: "Play 20 Grands Prix", symbol: "medal.fill", unlocked: earnedBadges.contains("veteran")),
            .init(id: "sharp", title: "Sharp", detail: "Score 70% in one Grand Prix", symbol: "scope", unlocked: earnedBadges.contains("sharp")),
            .init(id: "oracle", title: "Oracle", detail: "Call the winner 3 times", symbol: "eye.fill",
                  unlocked: earnedBadges.contains("oracle")),
            .init(id: "perfect", title: "Perfect", detail: "Get a Grand Prix 100% right", symbol: "sparkles", unlocked: earnedBadges.contains("perfect")),
            .init(id: "loyal", title: "Loyal", detail: "Keep a season pick for 10 Grands Prix", symbol: "lock.fill", unlocked: earnedBadges.contains("loyal")),
            .init(id: "social", title: "Social", detail: "Add a friend", symbol: "person.2.fill", unlocked: earnedBadges.contains("social")),
            .init(id: "founder", title: "Founder", detail: "Own a group", symbol: "crown.fill", unlocked: earnedBadges.contains("founder")),
        ]
    }
}


// MARK: - Éléments partagés

/// Icône + texte sur une ligne ; le texte rétrécit plutôt que d'être coupé (boutons étroits de l'écran large).
func pFitLabel(_ title: LocalizedStringKey, _ symbol: String) -> some View {
    HStack(spacing: 6) {
        Image(systemName: symbol)
        Text(title).lineLimit(1).minimumScaleFactor(0.5)
    }.frame(maxWidth: .infinity)
}

struct PStatTile: View {
    let title: LocalizedStringKey, value: String
    /// Cinq tuiles sur une ligne (écran large) : marges réduites, texte qui peut rétrécir.
    var compact = false
    var body: some View {
        VStack(spacing: 4) {
            Text(verbatim: value).font(.px(18)).foregroundStyle(PPalette.good).lineLimit(1).minimumScaleFactor(0.5)
            Text(title).font(.px(10, .regular)).foregroundStyle(PPalette.dim).multilineTextAlignment(.center)
                .lineLimit(compact ? 2 : nil).minimumScaleFactor(compact ? 0.7 : 1)
        }.frame(maxWidth: .infinity).pCard(padding: compact ? 6 : 14)
    }
}

struct PBadgesCard: View {
    let badges: [PBadgeDef]
    var stretch: Alignment?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PTitle("Badges · \(badges.filter(\.unlocked).count)/\(badges.count)")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 60), spacing: 8)], spacing: 8) {
                ForEach(badges) { b in
                    VStack(spacing: 4) {
                        Image(systemName: b.unlocked ? b.symbol : "lock.fill").font(.system(size: 20))
                            .foregroundStyle(b.unlocked ? PPalette.warn : PPalette.dim).frame(height: 24)
                        Text(b.title).font(.px(10)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .background(Color.white.opacity(b.unlocked ? 0.1 : 0.04), in: PixelShape(notch: 3))
                    .opacity(b.unlocked ? 1 : 0.55)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(b.title)).accessibilityHint(Text(b.detail))
                }
            }
        }.pCard(stretch: stretch)
    }
}

/// Barres de score par Grand Prix : l'évolution du joueur.
struct PHistoryChart: View {
    let rounds: [PRound]
    var stretch: Alignment?
    var barHeight: CGFloat = 80
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PTitle("Form · score per Grand Prix")
            if rounds.isEmpty {
                Text("No race played yet.").font(.px(12, .regular)).foregroundStyle(PPalette.dim)
            } else if stretch != nil {
                // Écran large : les barres prennent toute la hauteur que le panneau leur laisse.
                GeometryReader { geo in bars(maxBar: max(20, geo.size.height - 32)).frame(height: geo.size.height, alignment: .bottom) }
            } else {
                bars(maxBar: barHeight).frame(height: barHeight + 30, alignment: .bottom)
            }
        }.pCard(stretch: stretch)
    }

    private func bars(maxBar: CGFloat) -> some View {
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(rounds) { r in
                VStack(spacing: 3) {
                    Text(verbatim: "\(r.score)").font(.px(9)).foregroundStyle(PPalette.dim)
                    Rectangle().fill(PPalette.good.opacity(0.35 + 0.65 * r.pct)).frame(height: max(4, maxBar * r.pct))
                    Text(verbatim: "\(r.round)").font(.px(9, .regular)).foregroundStyle(PPalette.dim)
                }.frame(maxWidth: .infinity)
            }
        }
    }
}

// MARK: - Fiche joueur

struct PPlayerView: View {
    @Environment(PredictionsStore.self) private var store
    @Environment(\.appIsInnerScreen) private var inner
    @Environment(\.appMenuInset) private var menuInset
    let id: String

    var body: some View {
        Group {
            if let d = store.playerData(id) {
                if inner { wideBody(d) } else { narrowBody(d) }
            } else {
                VStack(spacing: 12) {
                    if let message = store.message { Text(verbatim: message).font(.px(12, .regular)).foregroundStyle(.red) } else { ProgressView() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(24)
            }
        }
        .navigationTitle(inner ? "" : (store.member(id)?.name ?? "")).navigationBarTitleDisplayMode(.inline)
        .task { store.message = nil; await store.loadPlayer(id) }
    }

    private func narrowBody(_ d: PPlayerData) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                hero(d)
                if !d.isMe { PPlayerActions(id: d.member.id) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 10)], spacing: 10) { stats(d) }
                PBadgesCard(badges: d.badges)
                PHistoryChart(rounds: d.rounds)
                seasonCard(d)
                picksCard(d)
            }
            .frame(maxWidth: 700).padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity)
        }
    }

    /// Duo ouvert : à gauche, fixes, la carte du joueur, ses statistiques, ses badges et sa forme ; à droite, ses choix qui défilent.
    private func wideBody(_ d: PPlayerData) -> some View {
        GeometryReader { geo in
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 14) {
                    hero(d, compact: true)
                    if !d.isMe { PPlayerActions(id: d.member.id) }
                    HStack(spacing: 8) { stats(d, compact: true) }
                    PBadgesCard(badges: d.badges, stretch: .topLeading)
                    PHistoryChart(rounds: d.rounds, stretch: .topLeading, barHeight: 36)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: 14) {
                    seasonCard(d)
                    picksCard(d, scrolls: true)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: geo.size.height - 24)
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
    }

    @ViewBuilder private func stats(_ d: PPlayerData, compact: Bool = false) -> some View {
        PStatTile(title: "Winner hit rate", value: pct(d.winRate), compact: compact)
        PStatTile(title: "Pole hit rate", value: pct(d.poleRate), compact: compact)
        PStatTile(title: "Races played", value: "\(d.played)", compact: compact)
        PStatTile(title: "Best Grand Prix", value: d.best.map { "\($0) pts" } ?? "—", compact: compact)
        PStatTile(title: "Average score", value: pct(d.average), compact: compact)
    }

    private func pct(_ v: Double) -> String { String(format: "%.0f%%", v * 100) }

    private func hero(_ d: PPlayerData, compact: Bool = false) -> some View {
        let size: CGFloat = compact ? 84 : 130
        let helmet = PHelmetView(helmet: d.member.helmet, animated: true).frame(width: size, height: size * 70 / 72)
        if compact {
            return AnyView(HStack(spacing: 16) {
                helmet
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: d.member.name).font(.px(22))
                    Text(verbatim: d.rank.map { "#\($0)" } ?? "—").font(.px(12)).foregroundStyle(PPalette.warn)
                }
                Spacer(minLength: 0)
            }.pCard())
        }
        return AnyView(VStack(spacing: 8) {
            helmet
            Text(verbatim: d.member.name).font(.px(22))
            Text(verbatim: d.rank.map { "#\($0)" } ?? "—").font(.px(12)).foregroundStyle(PPalette.warn)
        }.frame(maxWidth: .infinity).pCard())
    }

    private func seasonCard(_ d: PPlayerData) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PTitle("Season picks")
            ForEach(d.season, id: \.0) { q, picks in
                HStack {
                    Image(systemName: q.symbol).frame(width: 22)
                    Text(q.title).font(.px(12))
                    Spacer()
                    if picks.isEmpty { Text("—").foregroundStyle(PPalette.dim) }
                    ForEach(picks.prefix(3), id: \.self) { p in
                        if q.isTeam { Text(verbatim: PRoster.team(p)?.name ?? p).font(.px(12)) } else { PDriverTag(id: p) }
                    }
                }
            }
            Text("Streak multipliers are private.").font(.px(10, .regular)).foregroundStyle(PPalette.dim)
        }.pCard()
    }

    /// `scrolls` (écran large) : le panneau remplit la place restante et la liste des Grands Prix défile seule.
    private func picksCard(_ d: PPlayerData, scrolls: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PTitle("Grand Prix picks")
            if d.rounds.isEmpty { Text("No race played yet.").font(.px(12, .regular)).foregroundStyle(PPalette.dim) }
            if scrolls { ScrollView { roundRows(d) }.scrollIndicators(.hidden) } else { roundRows(d) }
        }.pCard(stretch: scrolls ? .topLeading : nil)
    }

    private func roundRows(_ d: PPlayerData) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(d.rounds.reversed()) { r in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 8) {
                        line("Starting grid", r.grid)
                        line("Race finish", r.finish)
                        if let f = r.fastestLap { line("Fastest lap", [f]) }
                    }.padding(.top, 6)
                } label: {
                    HStack {
                        Text(verbatim: "Round \(r.round)").font(.px(13))
                        Spacer()
                        Text(verbatim: "\(r.score) / \(r.max)").font(.px(13)).foregroundStyle(PPalette.good)
                    }
                }
                .tint(PPalette.dim)
            }
        }
    }

    private func line(_ title: LocalizedStringKey, _ ids: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.px(10, .regular)).foregroundStyle(PPalette.dim)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(ids.enumerated()), id: \.offset) { i, d in
                        HStack(spacing: 3) {
                            if ids.count > 1 { Text(verbatim: "P\(i + 1)").font(.px(9)).foregroundStyle(PPalette.dim) }
                            PDriverTag(id: d)
                        }
                    }
                }
            }
        }
    }
}
