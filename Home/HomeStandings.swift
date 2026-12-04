import SwiftUI

/// Une ligne de classement (pilote, écurie ou résultat de course).
struct HomeStandingRow: Identifiable, Equatable {
    let id: String
    let position: Int
    let title: String
    var subtitle = ""
    let colour: Color
    let valueText: String
    var points = 0.0
    /// Textes à traduire à l'affichage (la langue de l'app peut changer sans recharger les données).
    var isWinner = false
    var isLeader = false
    var gapToLeader: Double?
    /// Longueur de la barre (0…1) ; nil = pas de barre (podium).
    var fraction: Double?
}

/// Une page de la carte : classement pilotes, constructeurs, podium de la dernière course, écurie favorite.
struct HomeStandingsPage: Identifiable, Equatable {
    let id: String
    let title: String
    let icon: String
    let rows: [HomeStandingRow]
}

/// Carte « classements » : pages qui défilent seules (et au balayage), liste qui défile seule quand elle dépasse la hauteur visible.
struct HomeStandingsCard: View {
    let pages: [HomeStandingsPage]
    /// Lignes visibles ; la carte pleine hauteur (iPhone Duo) en affiche davantage.
    var visibleRows = 4
    /// La liste prend toute la hauteur offerte au lieu de `visibleRows` lignes.
    var fillsHeight = false
    /// Reçoit la hauteur à l'écran du toucher.
    let openAll: (CGFloat) -> Void

    @State private var index = 0
    @State private var direction = 1
    @State private var scroll = ScrollPosition(edge: .top)
    @State private var lastTouch = Date.distantPast
    @State private var scrollEdges: (top: CGFloat, bottom: CGFloat) = (0, 0)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.homeConcentric) private var concentric
    @Environment(\.appSettingsPresented) private var settingsPresented
    @State private var offsetY: CGFloat = 0

    private let rowHeight: CGFloat = 46
    /// Deux colonnes : même rayon que la carte Grand Prix.
    private var cardRadius: CGFloat { concentric ? homeSideCardRadius : 26 }
    private var page: HomeStandingsPage { pages[min(index, pages.count - 1)] }
    private var idle: Bool { Date().timeIntervalSince(lastTouch) > 10 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            ZStack(alignment: .top) {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(page.rows.enumerated()), id: \.element.id) { i, row in
                            HomeStandingRowView(row: row, index: i, direction: direction).frame(height: rowHeight)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollPosition($scroll)
                .onScrollPhaseChange { _, phase in if phase == .interacting { lastTouch = .now } } // le doigt suspend le pilote automatique
                // distance au haut / au bas de la liste : les fondus n'apparaissent que du côté où il reste des lignes
                .onScrollGeometryChange(for: [CGFloat].self) { g in
                    [g.contentOffset.y, max(0, g.contentSize.height - g.containerSize.height - g.contentOffset.y)]
                } action: { _, v in offsetY = v[0]; scrollEdges = (min(1, v[0] / 24), min(1, v[1] / 24)) }
                .id(page.id)
                .transition(.asymmetric(insertion: .identity,
                                        removal: .opacity.combined(with: .offset(x: CGFloat(-direction) * 40))))
            }
            .frame(minHeight: fillsHeight ? 0 : rowHeight * CGFloat(visibleRows),
                   maxHeight: fillsHeight ? .infinity : rowHeight * CGFloat(visibleRows))
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .black.opacity(1 - scrollEdges.top), location: 0), .init(color: .black, location: 0.24),
                                         .init(color: .black, location: 0.76), .init(color: .black.opacity(1 - scrollEdges.bottom), location: 1)],
                                 startPoint: .top, endPoint: .bottom))
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
        .modifier(HomeTileAmbient(radius: cardRadius, tint: Color(red: 0.96, green: 0.77, blue: 0.39), phase: 1.3, drift: false))
        .modifier(HomeGlass(radius: cardRadius))
        .contentShape(homeCardShape(radius: cardRadius, concentric: concentric))
        .onTapGesture(coordinateSpace: .global) { openAll($0.y) }
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { v in
            let dx = v.translation.width
            guard abs(dx) > 40, abs(dx) > abs(v.translation.height) * 1.5 else { return }
            lastTouch = .now
            go(dx < 0 ? 1 : -1)
            HomeHaptics.selection()
        })
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .task(id: pages.map(\.id)) { await autopilot() }
        // Réglages ouverts : le défilement en cours s'arrête là où il est.
        .onChange(of: settingsPresented) { _, presented in
            if presented { withAnimation(.linear(duration: 0.01)) { scroll.scrollTo(y: offsetY) } }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Label {
                switch page.id {
                case "drivers": Text("Championnat pilotes")
                case "teams": Text("Championnat constructeurs")
                case "podium": Text("Podium · \(page.title)")
                default: Text(verbatim: page.title)
                }
            } icon: { Image(systemName: page.icon) }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(red: 0.96, green: 0.77, blue: 0.39))
                .contentTransition(.opacity)
            Spacer()
            if pages.count > 1 {
                HStack(spacing: 5) {
                    ForEach(pages.indices, id: \.self) { i in
                        Capsule().fill(.white.opacity(i == index ? 0.9 : 0.25)).frame(width: i == index ? 16 : 5, height: 5)
                    }
                }
                .animation(.smooth(duration: 0.4), value: index)
            }
            Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
        }
    }

    private func go(_ delta: Int) {
        guard pages.count > 1 else { return }
        direction = delta
        withAnimation(.smooth(duration: 0.4)) { index = (index + delta + pages.count) % pages.count }
        scroll.scrollTo(edge: .top)
    }

    /// Tant que personne ne touche la carte : liste qui défile, puis page suivante. Une interaction suspend le tout 10 s.
    /// shortcut: durées fixes (3 s en haut, défilement, 2,5 s en bas), à adapter si les listes changent de taille.
    private func autopilot() async {
        guard !reduceMotion, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3))
            guard idle, !settingsPresented else { try? await Task.sleep(for: .seconds(2)); continue }
            let extra = max(0, page.rows.count - visibleRows)
            let travel = Double(extra) * 0.5
            if extra > 0 { withAnimation(.easeInOut(duration: travel)) { scroll.scrollTo(edge: .bottom) } }
            try? await Task.sleep(for: .seconds(travel + 2.5))
            if idle, !settingsPresented { go(1) }
        }
    }
}

/// Même carte, contenu factice : elle occupe sa place pendant que les classements arrivent.
struct HomeStandingsSkeleton: View {
    var visibleRows = 4
    var fillsHeight = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.homeConcentric) private var concentric
    @State private var dim = false
    private var cardRadius: CGFloat { concentric ? homeSideCardRadius : 26 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { bar(150, 12); Spacer(); bar(46, 5) }.frame(height: 18)
            VStack(spacing: 0) {
                ForEach(0..<visibleRows, id: \.self) { i in
                    HStack(spacing: 12) {
                        bar(16, 16).frame(width: 22)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack { bar(118 - CGFloat(i % 3) * 16, 11); Spacer(); bar(34, 11) }
                            bar(72, 8)
                            GeometryReader { p in bar(p.size.width * max(0.25, 1 - CGFloat(i) * 0.14), 5) }.frame(height: 5)
                        }
                    }
                    .frame(height: 46)
                }
                if fillsHeight { Spacer(minLength: 0) }
            }
        }
        .opacity(dim ? 0.55 : 1)
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
        .modifier(HomeGlass(radius: cardRadius))
        .clipShape(homeCardShape(radius: cardRadius, concentric: concentric))
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Chargement des classements"))
    }

    private func bar(_ width: CGFloat, _ height: CGFloat) -> some View {
        Capsule().fill(.white.opacity(0.22)).frame(width: width, height: height)
    }
}

private struct HomeStandingRowView: View {
    let row: HomeStandingRow
    let index: Int
    let direction: Int
    @State private var shown = false

    var body: some View {
        HStack(spacing: 12) {
            Text("\(row.position)").font(.headline.monospacedDigit()).frame(width: 22)
                .foregroundStyle(row.fraction == nil ? medal : .primary)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: row.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Group {
                            if row.isLeader { Text("Leader du championnat") }
                            else if let gap = row.gapToLeader { Text("à \(gap.formatted(.number.precision(.fractionLength(0...1)))) pts du leader") }
                            else if !row.subtitle.isEmpty { Text(verbatim: row.subtitle) }
                        }
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Group { if row.isWinner { Text("Vainqueur") } else { Text(verbatim: row.valueText) } }
                        .font(.subheadline.weight(.bold)).monospacedDigit()
                }
                if let f = row.fraction {
                    GeometryReader { p in
                        Capsule().fill(row.colour.opacity(0.9)).frame(width: max(8, p.size.width * f) * (shown ? 1 : 0.02))
                    }
                    .frame(height: 5)
                }
            }
        }
        .offset(x: shown ? 0 : CGFloat(direction) * 56)
        .opacity(shown ? 1 : 0)
        .onAppear { withAnimation(.smooth(duration: 0.6).delay(0.25 + Double(min(index, 7)) * 0.05)) { shown = true } }
    }

    private var medal: Color {
        switch row.position {
        case 1: return Color(red: 1, green: 0.82, blue: 0.3)
        case 2: return Color(white: 0.8)
        case 3: return Color(red: 0.85, green: 0.55, blue: 0.3)
        default: return .primary
        }
    }
}
