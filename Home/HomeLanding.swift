import SwiftUI

/// Destinations ouvertes depuis l'accueil. Les écrans eux-mêmes (écuries, motoristes, pilotes, analyses) restent
/// ceux de HomeView.swift : seul le moyen d'y accéder est défini ici.
enum HomeTarget: Hashable {
    case route(FormuliveHomeRoute)
    case teams, engines, drivers, circuits
}

/// Rayon commun des grandes cartes en deux colonnes (Grand Prix, classements).
let homeSideCardRadius: CGFloat = 44

/// Page d'accueil : en-tête, carte du prochain Grand Prix, accès rapides, puis les quatre rubriques en mosaïque.
struct HomeLandingView: View {
    @Binding var season: Int
    let seasons: [Int]
    let meeting: FormuliveHomeMeeting?
    let hasAppeared: Bool
    let serverURL: URL
    let open: (HomeTarget) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.locale) private var locale
    @Environment(\.homeConcentric) private var concentric
    @State private var snapshot = HomeSeasonSnapshot()
    @State private var scrollY: CGFloat = 0
    @State private var rawScroll: CGFloat = 0
    /// Bord bas de la carte Grand Prix sans son décalage de défilement (+ rawScroll = coordonnées écran) : le contenu qui défile s'y floute puis disparaît.
    @State private var heroBottom: CGFloat = 0
    @State private var heroFrame = CGRect.zero
    @State private var overview: HomeOverviewRequest?
    @AppStorage(HomeDebug.cycleKey) private var debugCycle = false
    @AppStorage(HomeDebug.liveKey) private var debugLive = false

    var body: some View {
        Group {
            if usesSideLayout { sideLayout } else { scrollingLayout }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height } action: { isLandscape = $0 }
        .allowsHitTesting(overview == nil)
        .accessibilityHidden(overview != nil)
        .overlay {
            if let overview {
                HomeGrandPrixOverview(request: overview, serverURL: serverURL) {
                    open(.route(.raceCenter))
                } close: {
                    self.overview = nil
                    heroLastTouch = Date()
                }
            }
        }
        .homeVerticalBarProbe($hasVerticalBar)
        // ouverture de l'app : le relief du fond se resserre pendant que les cartes arrivent
        .background {
            HomeAmbient(theme: snapshot.theme)
                .scaleEffect(hasAppeared || reduceMotion ? 1 : 1.35)
                .opacity(hasAppeared ? 1 : 0)
                .animation(reduceMotion ? .easeOut(duration: 0.3) : .easeOut(duration: 1.4), value: hasAppeared)
        }
        // le fond topographique réagit aux doigts ; un doigt sur la carte Grand Prix arrête sa rotation
        .background {
            HomeTouchObserver { point in
                heroTouched = heroFrame.offsetBy(dx: 0, dy: usesSideLayout ? 0 : rawScroll).contains(point)
            } onUp: {
                if heroTouched { heroTouched = false; heroLastTouch = Date() }
            }
        }
        .onDisappear { heroTouched = false }
        .task(id: season) {
            await snapshot.load(year: season)
            // en parallèle : le tracé (catalogue FIA) ne doit pas retarder les classements
            async let track: Void = snapshot.loadTrack(year: season, serverURL: serverURL)
            await snapshot.loadStandings(year: season)
            await track
        }
        // Le Grand Prix du moment (en cours, sinon le prochain) s'affiche d'abord, puis la carte parcourt les
        // Grands Prix à venir (10 s chacun ; en debug, toute la saison en boucle). Tant qu'un doigt est sur la carte ou que
        // l'aperçu est ouvert, rien ne bouge ; la rotation reprend 10 s après, à partir du Grand Prix laissé à l'écran.
        .task(id: "\(snapshot.races.count)|\(season)") {
            guard meeting == nil, !snapshot.races.isEmpty else { return }
            var lastMove = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                let now = Date()
                guard !Task.isCancelled, !heroTouched, overview == nil,
                      now.timeIntervalSince(max(lastMove, heroLastTouch)) >= 10,
                      let current = snapshot.shownIndex,
                      let next = debugCycle && APP_DEBUG ? (current + 1) % snapshot.races.count
                        : HomeSeasonSnapshot.rotationIndex(after: current, ends: snapshot.races.map(\.end), now: now)
                else { continue }
                lastMove = now
                heroDirection = next > current ? 1 : -1
                snapshot.setPreview(next)
                // sans attendre : un tracé lent à arriver ne doit pas retarder la rotation
                Task { await snapshot.loadTrack(year: season, serverURL: serverURL) }
            }
        }
        .onChange(of: season) { snapshot.setPreview(nil); overview = nil; heroLastTouch = .distantPast }
        .onChange(of: debugCycle) { _, on in
            guard !on else { return }
            snapshot.setPreview(nil); Task { await snapshot.loadTrack(year: season, serverURL: serverURL) }
        }
    }

    /// Menu latéral (iPhone Duo ouvert, iPad), largeur régulière et page plus large que haute :
    /// deux colonnes sans défilement. En portrait, la page défile.
    @State private var hasVerticalBar = false
    @State private var isLandscape = true
    private var usesSideLayout: Bool { hasVerticalBar && sizeClass == .regular && isLandscape }
    /// Bord bas du Grand Prix pour le flou de défilement ; 0 désactive l'effet (rien ne défile en deux colonnes).
    private var blurEdge: CGFloat { usesSideLayout ? 0 : heroBottom + rawScroll }

    private var scrollingLayout: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                // sans flou : la carte reste collée en haut hors de son cadre, un flou y couperait les touchers
                hero.intro(hasAppeared, reduceMotion, delay: 0.15, from: -60, blurred: false).zIndex(1)
                if showsStandings {
                    standings().heroEdgeBlur(blurEdge).scrollReveal().intro(hasAppeared, reduceMotion, delay: 0.4, from: 40)
                }
                mosaic
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 32)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in rawScroll = max(y, 0); scrollY = min(rawScroll, 500) }
    }

    /// Moitié gauche : Grand Prix en haut (un quart de l'écran), rubriques en bas. Moitié droite : classements.
    /// Marge identique sur les quatre côtés ; les coins suivent le rayon de l'écran moins cette marge.
    private var sideLayout: some View {
        GeometryReader { geometry in
            let margin: CGFloat = 16
            let height = max(1, geometry.size.height - 2 * margin)
            let cell = (height - gap) / 2
            let rows = max(4, Int((height - 36 - 10 - 24) / 46))
            let tileHeight = max(60, (cell - gap) / 2)
            HStack(alignment: .top, spacing: gap) {
                VStack(alignment: .leading, spacing: gap) {
                    heroCard(0, fullHeight: cell, radius: homeSideCardRadius).intro(hasAppeared, reduceMotion, delay: 0.15, from: -60)
                    Grid(horizontalSpacing: gap, verticalSpacing: gap) {
                        GridRow {
                            tile(.drivers, "Pilotes", "Carrières, statistiques et chronos", .helmet, gpColour, height: tileHeight, compact: true)
                            tile(.teams, "Écuries", "Constructeurs et palmarès", .car, gpColour, height: tileHeight, compact: true)
                        }
                        GridRow {
                            tile(.engines, "Motoristes", "Fournisseurs et résultats", .engine, gpColour, height: tileHeight, compact: true)
                            tile(.circuits, "Analyse", "Résultats, chronos, pneus et décisions FIA",
                                 .chart, gpColour, height: tileHeight, compact: true)
                        }
                    }
                }
                if showsStandings {
                    standings(visibleRows: rows, fillsHeight: true).intro(hasAppeared, reduceMotion, delay: 0.4, from: 40)
                } else { Color.clear }
            }
            .frame(height: height)
            .padding(.horizontal, margin)
            .padding(.vertical, margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .environment(\.homeConcentric, true)
        // Sur iPad la barre d'état occupe le haut : sa zone sûre est conservée.
        .ignoresSafeArea(.container, edges: UIDevice.current.userInterfaceIdiom == .pad ? [] : .vertical)
    }

    // MARK: - Carte principale

    @State private var heroDirection = 1
    @State private var heroLastTouch = Date.distantPast
    @State private var heroTouched = false

    private let heroFull: CGFloat = 320, heroCompact: CGFloat = 100
    /// 0 = carte complète, 1 = carte comprimée collée en haut (même carte : verre, paysage, titre, tout est conservé).
    /// Décélération en fin de course (pente nulle à 1) : la carte ne s'arrête pas net. Plage plus longue que la hauteur gagnée, pour garder ~1:1 au départ.
    private var collapse: Double { let x = Double(min(1, max(0, scrollY / 420))); return 1 - pow(1 - x, 3) }

    private var hero: some View {
        let c = collapse
        return Color.clear.frame(height: heroFull).overlay(alignment: .top) { heroCard(c) }
    }

    private func heroCard(_ c: Double, fullHeight: CGFloat? = nil, radius: CGFloat = 32) -> some View {
        let full = fullHeight ?? heroFull
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                if kind == .live { HStack(spacing: 6) { PulsingDot(); Text("En direct") }.font(.footnote.weight(.semibold)).foregroundStyle(.green) }
                Spacer()
            }
            .frame(height: 24 * (1 - c)).opacity(1 - c)
            Spacer(minLength: 0)
            ZStack(alignment: .bottomLeading) {
                // pied complet : les tuiles du compte à rebours rétrécissent avec la carte puis disparaissent
                heroFooter.redacted(reason: snapshot.isLoading && meeting == nil ? .placeholder : [])
                    .scaleEffect(1 - 0.5 * c, anchor: .bottomLeading)
                    .opacity(1 - min(1, c * 2.5))
                dateLabel(c)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 22 - 8 * c)
        .frame(height: full - (full - heroCompact) * c)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                Color(white: 0.07).opacity(min(1, c * 4)) // une fois collée, rien ne doit transparaître du contenu qui défile dessous
                // Verre cannelé (dégradé + paysage + titre) : le contenu change à travers le verre quand le Grand Prix change.
                HomeGlassHero(content: heroContent, direction: heroDirection, scroll: scrollY, compact: c)
                HomeTrackBackdrop(theme: snapshot.theme, track: snapshot.track, fast: kind == .live).opacity(1 - min(1, c * 2.5))
            }
        }
        .modifier(HomeGlass(radius: radius - 8 * c))
        .clipShape(homeCardShape(radius: radius - 8 * c, concentric: concentric))
        .opacity(overview == nil ? 1 : 0) // l'aperçu part de cette tuile : elle ne doit pas rester visible dessous
        .offset(y: rawScroll) // reste en haut de l'écran pendant que la page défile
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { heroFrame = $0; heroBottom = $0.maxY }
        // Tap = aperçu du Grand Prix ; glissement horizontal = Grand Prix précédent / suivant (un Button prenait le glissement pour un tap).
        .contentShape(homeCardShape(radius: radius, concentric: concentric))
        .onTapGesture { openOverview(compact: c, radius: radius - 8 * c) }
        .accessibilityAddTraits(.isButton)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: [heroTitle, heroCountry, dateText].filter { !$0.isEmpty }.joined(separator: ", ")))
        .simultaneousGesture(heroSwipe)
    }

    /// Grand glissement horizontal sur la carte (ou la barre compacte) : Grand Prix précédent / suivant.
    private var heroSwipe: some Gesture {
        DragGesture(minimumDistance: 24).onEnded { v in
            let dx = v.translation.width, dy = v.translation.height
            guard abs(dx) > 48 || abs(v.predictedEndTranslation.width) > 280, abs(dx) > abs(dy) * 1.5 else { return }
            step(dx < 0 ? 1 : -1)
        }
    }

    private func step(_ delta: Int) {
        guard meeting == nil, let i = snapshot.shownIndex, snapshot.races.indices.contains(i + delta) else { return }
        heroDirection = delta
        heroLastTouch = Date()
        snapshot.setPreview(i + delta)
        HomeHaptics.selection()
        Task { await snapshot.loadTrack(year: season, serverURL: serverURL) }
    }

    /// La carte s'étend en aperçu ; sans Grand Prix connu (chargement, échec), le centre de course directement.
    private func openOverview(compact: Double, radius: CGFloat) {
        guard let race = heroRace else { open(.route(.raceCenter)); return }
        HomeHaptics.navigation()
        // la carte reste à l'écran pendant le défilement grâce à un décalage de `rawScroll`
        overview = HomeOverviewRequest(race: race, season: season, content: heroContent, dates: dateText, theme: snapshot.theme,
                                       track: snapshot.track, frame: usesSideLayout ? heroFrame : heroFrame.offsetBy(dx: 0, dy: rawScroll),
                                       radius: radius, compact: compact)
    }

    private var heroContent: HomeHeroContent {
        HomeHeroContent(theme: snapshot.theme, title: heroTitle, country: heroCountry, location: heroRace?.location ?? "")
    }

    private enum HeroKind { case live, other }
    private var kind: HeroKind {
        if meeting?.isLive == true || (APP_DEBUG && debugLive) { return .live }
        if meeting != nil { return .other }
        if let race = heroRace, snapshot.previewIndex != nil { return race.start <= Date() && Date() <= race.end ? .live : .other }
        if case .live = snapshot.phase() { return .live }
        return .other
    }
    private var heroRace: HomeSeasonSnapshot.Race? { snapshot.heroRace }
    private var heroTitle: String {
        if let meeting { return meeting.title }
        return heroRace?.location ?? String(localized: "Au cœur de la course", locale: locale)
    }
    private var heroCountry: String {
        if meeting != nil { return "" }
        if let race = heroRace { return race.country }
        return snapshot.failed ? String(localized: "Calendrier indisponible", locale: locale) : ""
    }
    /// Dates du week-end de Grand Prix, ex. « 6–8 mars 2026 ».
    private var dateText: String {
        if let meeting { return meeting.subtitle }
        guard let race = heroRace, race.weekendStart <= race.start else { return "" }
        // intervalle localisé (« 20–22 novembre 2026 », « Nov 20 – 22, 2026 »…)
        return (race.weekendStart..<race.start).formatted(Date.IntervalFormatStyle(locale: locale, calendar: AppTimeZone.calendar, timeZone: AppTimeZone.current).day().month(.wide).year())
    }

    /// Coin inférieur gauche : la séance à venir avec son compte à rebours (semaine du Grand Prix), puis les dates.
    @ViewBuilder private var heroFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            if meeting == nil, let race = heroRace, race.isThisWeek(), let next = race.currentOrNextSession() {
                sessionCountdown(next.session, inProgress: next.inProgress)
            }
            Color.clear.frame(height: 20) // la ligne des dates (en bas à droite) reste libre
        }
    }
    private func sessionCountdown(_ session: HomeSeasonSnapshot.WeekendSession, inProgress: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: homeSessionName(session.name, locale: locale)).font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
            if inProgress {
                Text("En cours").font(.footnote.weight(.bold)).foregroundStyle(.green)
            } else {
                HomeCountdown(start: session.start)
            }
        }
    }

    /// Dates, toujours en bas à droite : texte complet sur la carte pleine, abrégé sur la carte comprimée (fondu enchaîné sans trou).
    private func dateLabel(_ c: Double) -> some View {
        let s = min(1, max(0, (c - 0.3) / 0.4))
        return ZStack(alignment: .bottomTrailing) {
            Text(verbatim: dateText).opacity(1 - s)
            Text(verbatim: shortDateText).opacity(s)
        }
        .font(.system(size: 15 - 2 * c, weight: .medium)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .bottomTrailing)
    }
    private var shortDateText: String {
        if let meeting { return meeting.subtitle }
        guard let race = heroRace, race.weekendStart <= race.start else { return "" }
        return (race.weekendStart..<race.start).formatted(Date.IntervalFormatStyle(locale: locale, calendar: AppTimeZone.calendar, timeZone: AppTimeZone.current).day().month(.abbreviated))
    }

    // MARK: - Championnat

    @AppStorage(HomeFavorites.teamNameKey) private var favouriteTeam = ""
    private var standingsPages: [HomeStandingsPage] { snapshot.standingsPages(favouriteTeam: favouriteTeam) }
    private var showsStandings: Bool { !standingsPages.isEmpty || snapshot.standingsLoading }

    private func standings(visibleRows: Int = 4, fillsHeight: Bool = false) -> some View {
        ZStack {
            if standingsPages.isEmpty {
                HomeStandingsSkeleton(visibleRows: visibleRows, fillsHeight: fillsHeight).transition(.opacity)
            } else {
                HomeStandingsCard(pages: standingsPages, visibleRows: visibleRows, fillsHeight: fillsHeight) { y in
                    // la liste passée sous la carte comprimée capte encore les touchers destinés à celle-ci
                    if y < blurEdge { openOverview(compact: collapse, radius: 32 - 8 * collapse) }
                    else { open(.route(.standings)) }
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: standingsPages.isEmpty)
    }

    // MARK: - Mosaïque des rubriques

    private let gap: CGFloat = 14
    private let small: CGFloat = 140
    @AppStorage(HomeFavorites.teamColourKey) private var favouriteHex = ""
    @AppStorage(HomeFavorites.driverColourKey) private var favouriteDriverHex = ""

    /// Couleur par défaut des rubriques : celle du Grand Prix affiché (éclaircie pour rester lisible sur le fond), elle change avec lui.
    private var gpColour: Color { snapshot.theme.primary.mix(with: .white, by: 0.25) }
    /// La monoplace prend la couleur de l'écurie favorite, le casque celle du pilote favori (sa dernière écurie).
    private var carColour: Color { HomeFavorites.colour(hex: favouriteHex) ?? gpColour }
    private var helmetColour: Color { HomeFavorites.colour(hex: favouriteDriverHex) ?? gpColour }

    private enum Art { case helmet, car, engine, chart }

    @ViewBuilder private var mosaic: some View {
        if sizeClass == .regular {
            HStack(spacing: gap) {
                tile(.drivers, "Pilotes", "Carrières, statistiques et chronos", .helmet, gpColour, height: small * 2 + gap)
                VStack(spacing: gap) {
                    tile(.teams, "Écuries", "Constructeurs, palmarès et pilotes", .car, gpColour, height: small)
                    tile(.engines, "Motoristes", "Fournisseurs, résultats et écuries équipées", .engine, gpColour, height: small)
                }
                tile(.circuits, "Analyse", "Résultats, chronos, pneus et décisions FIA",
                     .chart, gpColour, height: small * 2 + gap, compact: true)
            }
        } else {
            VStack(spacing: gap) {
                HStack(spacing: gap) {
                    tile(.drivers, "Pilotes", "Carrières, statistiques et chronos", .helmet, gpColour, height: small * 2 + gap)
                    VStack(spacing: gap) {
                        tile(.teams, "Écuries", "Constructeurs et palmarès", .car, gpColour, height: small, compact: true)
                        tile(.engines, "Motoristes", "Fournisseurs et résultats", .engine, gpColour, height: small, compact: true)
                    }
                }
                tile(.circuits, "Analyse", "Résultats, chronos, pneus et décisions FIA",
                     .chart, gpColour, height: small, compact: true)
            }
        }
    }

    /// Illustration en coin de tuile, rognée par le bord : casque (vectoriel), monoplace et bloc moteur (rendus du modèle 3D).
    @ViewBuilder private func artwork(_ art: Art, tint: Color, height: CGFloat) -> some View {
        switch art {
        case .helmet:
            fading(helmetColour) { HomePixelSprite(frames: HomeSprites.helmet, tint: $0, fps: 25.0 / 3) }
                .frame(width: height * 0.52).offset(x: -10, y: -10)
        case .car:
            fading(carColour) { HomePixelSprite(frames: HomeSprites.car, tint: $0, fps: 25.0 / 3) }
                .frame(width: 190).offset(x: 6, y: -8)
        case .engine:
            fading(gpColour) { HomePixelSprite(frames: HomeSprites.engine, tint: $0, fps: 25.0 / 3) }
                .frame(width: 112).offset(x: 2, y: -6)
        case .chart:
            fading(tint) { HomeLapChartArt(tint: $0) }.frame(width: 150, height: 70).offset(x: -14, y: -12)
        }
    }

    /// Les couleurs des illustrations se fondent d'un Grand Prix à l'autre au lieu de changer d'un coup.
    private func fading<V: View>(_ colour: Color, @ViewBuilder _ content: @escaping (Color) -> V) -> some View {
        HomeFadingColour(colour, content: content)
            .animation(.easeInOut(duration: 1.4), value: HomeFavorites.hex(colour))
    }

    private func tile(_ target: HomeTarget, _ title: LocalizedStringKey, _ subtitle: LocalizedStringKey,
                      _ art: Art, _ tint: Color, height: CGFloat, compact: Bool = false) -> some View {
        let order: Double = { switch target { case .drivers: return 0; case .teams: return 1; case .engines: return 2; default: return 3 } }()
        return Button { open(target) } label: {
            ZStack(alignment: .bottomTrailing) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(compact ? .subheadline.weight(.bold) : .headline).lineLimit(2).minimumScaleFactor(0.8)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(compact ? 2 : 3).padding(.top, 3)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(16)
            }
            // En arrière-plan : une illustration plus large que la tuile ne doit jamais élargir la mise en page.
            .background(alignment: .bottomTrailing) {
                artwork(art, tint: tint, height: height)
                    .scrollTransition { content, phase in content.offset(y: usesSideLayout ? 0 : phase.value * 30) } // parallaxe : le sprite glisse contre la tuile
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity).frame(height: height)
            .modifier(HomeTileAmbient(radius: 26, tint: tint, phase: order * 1.7, enabled: !usesSideLayout))
            .modifier(HomeGlass(radius: 26))
            .clipShape(homeCardShape(radius: 26, concentric: concentric))
            .contentShape(homeCardShape(radius: 26, concentric: concentric))
        }
        .buttonStyle(HomeTileStyle())
        .heroEdgeBlur(blurEdge)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { HomeTileFrames.shared.set(target, frame: $0, tint: tint) }
        .accessibilityElement(children: .combine)
        .modifier(HomeTileStagger(visible: hasAppeared, reduceMotion: reduceMotion, order: order))
    }

}

/// Le tracé du circuit, dessiné par une « voiture » (le point) : voir `HomeTrackRunner`.
struct HomeTrackBackdrop: View {
    let theme: HomeCountryTheme
    let track: [CGPoint]
    var fast = false

    var body: some View {
        HomeTrackComet(tint: .white, fast: fast, points: track)
            .shadow(color: .white.opacity(0.45), radius: 7)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Tracé fermé en points écran, avec abscisses curvilignes (pour avancer, projeter un point, extraire un tronçon).
private struct HomeTrackPoly {
    let pts: [CGPoint]
    let cum: [CGFloat]
    let length: CGFloat

    init?(_ raw: [CGPoint], in size: CGSize) {
        let valid = raw.filter { $0.x.isFinite && $0.y.isFinite }
        guard valid.count > 2 else { return nil }
        // même projection que « Analyse des Grands Prix », ajustée à la moitié droite de la carte
        let area = CGRect(x: size.width * 0.48, y: size.height * 0.06, width: size.width * 0.50, height: size.height * 0.88)
        let xs = valid.map(\.x), ys = valid.map(\.y)
        let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
        let scale = min(area.width / max(maxX - minX, .ulpOfOne), area.height / max(maxY - minY, .ulpOfOne))
        var p = valid.map { CGPoint(x: area.midX + ($0.x - (minX + maxX) / 2) * scale, y: area.midY + ($0.y - (minY + maxY) / 2) * scale) }
        p.append(p[0])
        var c: [CGFloat] = [0]
        for k in 1..<p.count { c.append(c[k - 1] + hypot(p[k].x - p[k - 1].x, p[k].y - p[k - 1].y)) }
        guard let total = c.last, total > 1 else { return nil }
        pts = p; cum = c; length = total
    }
    private func index(_ s: CGFloat) -> Int {
        var lo = 0, hi = cum.count - 2
        while lo < hi { let mid = (lo + hi + 1) / 2; if cum[mid] <= s { lo = mid } else { hi = mid - 1 } }
        return lo
    }
    func wrap(_ s: CGFloat) -> CGFloat { let r = s.truncatingRemainder(dividingBy: length); return r < 0 ? r + length : r }
    func point(at s: CGFloat) -> CGPoint {
        let s = wrap(s), k = index(s), seg = cum[k + 1] - cum[k]
        let t = seg > 0 ? (s - cum[k]) / seg : 0
        return CGPoint(x: pts[k].x + (pts[k + 1].x - pts[k].x) * t, y: pts[k].y + (pts[k + 1].y - pts[k].y) * t)
    }
    /// Direction de marche (rad) : un peu en avant et en arrière pour lisser les angles du tracé.
    func heading(at s: CGFloat) -> CGFloat {
        let a = point(at: s - 4), b = point(at: s + 4)
        return atan2(b.y - a.y, b.x - a.x)
    }
    /// Point du tracé le plus proche de `p` : abscisse et distance.
    func nearest(to p: CGPoint) -> (s: CGFloat, d: CGFloat) {
        var best = (s: CGFloat(0), d: CGFloat.greatestFiniteMagnitude)
        for k in 0..<(pts.count - 1) {
            let a = pts[k], b = pts[k + 1], dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
            let t = l2 > 0 ? min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2)) : 0
            let d = hypot(p.x - (a.x + dx * t), p.y - (a.y + dy * t))
            if d < best.d { best = (cum[k] + sqrt(l2) * t, d) }
        }
        return best
    }
    /// Tronçon de `length` à partir de `start` (en revenant au début si on passe la ligne d'arrivée).
    func path(from start: CGFloat, length len: CGFloat) -> Path {
        var path = Path()
        guard len > 0 else { return path }
        let s0 = wrap(start), len = min(len, length)
        path.move(to: point(at: s0))
        var s = s0, left = len
        while left > 0 {
            let k = index(s), next = k + 1 < cum.count ? cum[k + 1] : length
            let step = min(left, max(0.01, next - s))
            s += step; left -= step
            if s >= length - 0.001 { s = 0 }
            path.addLine(to: point(at: s))
        }
        return path
    }
}

/// La voiture : au début aucun tracé ; le point rejoint le circuit, puis le fait apparaître en le parcourant.
/// Au changement de Grand Prix l'ancien tracé s'efface ; le point file vers le point le plus proche du nouveau tracé et le rejoint
/// dans le sens de la course, en tournant avec un rayon minimal (jamais d'angle droit à pleine vitesse).
@MainActor private final class HomeTrackRunner {
    struct Frame {
        var oldTrail: (path: Path, alpha: Double)?
        var trail = Path()
        var tail: [(path: Path, alpha: Double, width: CGFloat)] = []
        var ball: CGPoint?
        var ballAlpha = 0.0
    }
    private enum Mode { case hidden, approach, draw }

    private var raw: [CGPoint] = []
    private var key = Int.min
    private var size = CGSize.zero
    private var poly: HomeTrackPoly?
    private var old: (poly: HomeTrackPoly, start: CGFloat, drawn: CGFloat, since: Double)?
    private var mode = Mode.hidden
    private var pos = CGPoint.zero, heading = 0.0
    private var spawned = false
    private var u = 0.0, drawn = 0.0           // progression sur le tour (0…1) et part déjà tracée
    private var last = 0.0, ballAlpha = 0.0, approachTime = 0.0
    private var history: [CGPoint] = []
    private let turnRadius: CGFloat = 24

    private static func key(_ p: [CGPoint]) -> Int {
        var h = Hasher(); h.combine(p.count); if let f = p.first { h.combine(f.x); h.combine(f.y) }
        if p.count > 2 { h.combine(p[p.count / 2].x); h.combine(p[p.count / 2].y) }
        return h.finalize()
    }
    private func wrapAngle(_ a: Double) -> Double { atan2(sin(a), cos(a)) }

    func step(now: Double, size: CGSize, points: [CGPoint], period: Double) -> Frame {
        let dt = last == 0 ? 0 : min(0.1, now - last); last = now
        guard size.width > 1, size.height > 1 else { return Frame() }
        let newKey = Self.key(points)
        if newKey != key {
            // nouveau tracé : l'ancien (la part déjà dessinée) s'efface
            if let poly, mode == .draw, drawn > 0 { old = (poly, CGFloat(u - drawn) * poly.length, CGFloat(drawn) * poly.length, now) }
            key = newKey; raw = points; self.size = size
            poly = HomeTrackPoly(points, in: size)
            if poly != nil {
                if !spawned { pos = CGPoint(x: -12, y: size.height * 0.5); heading = 0; spawned = true; history = [] }
                mode = .approach; approachTime = 0
            } else { mode = .hidden }
        } else if size != self.size {
            self.size = size
            poly = HomeTrackPoly(raw, in: size)
        }
        var frame = Frame()
        if let o = old {
            let a = 1 - (now - o.since) / 0.8
            if a <= 0 { old = nil } else { frame.oldTrail = (o.poly.path(from: o.start, length: o.drawn), a * a) }
        }
        guard let poly else {
            // en attendant le nouveau tracé, le point continue sa route (et revient vers le centre s'il sort de la carte)
            if spawned {
                let v: CGFloat = 84
                let inside = CGRect(origin: .zero, size: size).insetBy(dx: 24, dy: 24).contains(pos)
                if !inside {
                    let want = atan2(size.height / 2 - pos.y, size.width / 2 - pos.x)
                    let maxTurn = Double(v / turnRadius) * dt
                    heading += max(-maxTurn, min(maxTurn, wrapAngle(want - heading)))
                }
                pos.x += CGFloat(cos(heading)) * v * CGFloat(dt); pos.y += CGFloat(sin(heading)) * v * CGFloat(dt)
                history.append(pos); if history.count > 16 { history.removeFirst() }
            }

            // le point garde sa route ; il ne disparaît que s'il n'a jamais rejoint de tracé
            frame.ball = spawned ? pos : nil; frame.ballAlpha = ballAlpha
            if history.count > 1 {
                for k in 0..<(history.count - 1) {
                    var p = Path(); p.move(to: history[k]); p.addLine(to: history[k + 1])
                    let f = Double(k) / Double(history.count - 1)
                    frame.tail.append((p, 0.9 * f * f, 1.5 + 2.5 * CGFloat(f)))
                }
            }
            return frame
        }
        let speed = poly.length / CGFloat(period)
        switch mode {
        case .hidden: break
        case .approach:
            approachTime += dt
            ballAlpha = min(1, ballAlpha + dt / 0.3)
            let v = max(speed, 84)
            let (sc, d) = poly.nearest(to: pos)
            // poursuite : cap vers un point un peu en avant sur le tracé, braquage limité par le rayon de virage
            let look = min(90, 36 + d * 0.5)
            let target = poly.point(at: sc + look)
            let want = atan2(target.y - pos.y, target.x - pos.x)
            let maxTurn = Double(v / turnRadius) * dt
            heading += max(-maxTurn, min(maxTurn, wrapAngle(want - heading)))
            pos.x += CGFloat(cos(heading)) * v * CGFloat(dt); pos.y += CGFloat(sin(heading)) * v * CGFloat(dt)
            history.append(pos); if history.count > 16 { history.removeFirst() }
            // cap du tracé lissé sur ±14 pt (un tracé en lacets ne se « prend » pas image par image)
            let trackHeading = atan2(poly.point(at: sc + 14).y - poly.point(at: sc - 14).y, poly.point(at: sc + 14).x - poly.point(at: sc - 14).x)
            let aligned = abs(wrapAngle(Double(trackHeading) - heading)) < 0.5
            if (d < 4 && aligned) || (approachTime > 6 && d < 16) {
                mode = .draw; u = Double(sc / poly.length); drawn = 0
            }
        case .draw:
            ballAlpha = min(1, ballAlpha + dt / 0.3)
            let du = Double(speed) * dt / Double(poly.length)
            u = (u + du).truncatingRemainder(dividingBy: 1); drawn = min(1, drawn + du)
            pos = poly.point(at: CGFloat(u) * poly.length); heading = Double(poly.heading(at: CGFloat(u) * poly.length))
            history = []
        }
        frame.ball = pos; frame.ballAlpha = ballAlpha
        if mode == .draw {
            let s = CGFloat(u) * poly.length
            frame.trail = poly.path(from: s - CGFloat(drawn) * poly.length, length: CGFloat(drawn) * poly.length)
            // queue de comète : dégradé progressif jusqu'à la transparence
            let tailLen = min(CGFloat(drawn), 0.2) * poly.length, n = 14
            if tailLen > 2 {
                for k in 0..<n {
                    let f = Double(k) / Double(n)
                    frame.tail.append((poly.path(from: s - tailLen * CGFloat(k + 1) / CGFloat(n), length: tailLen / CGFloat(n) + 0.6),
                                       0.95 * pow(1 - f, 1.8), 4 - 2.2 * CGFloat(f)))
                }
            }
        } else if history.count > 1 {
            let n = history.count - 1
            for k in 0..<n {
                var p = Path(); p.move(to: history[k]); p.addLine(to: history[k + 1])
                let f = Double(k) / Double(n)
                frame.tail.append((p, 0.9 * f * f, 1.5 + 2.5 * CGFloat(f)))
            }
        }
        return frame
    }
}

private struct HomeTrackComet: View {
    let tint: Color
    let fast: Bool
    let points: [CGPoint]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var runner = HomeTrackRunner()

    var body: some View {
        GeometryReader { geo in
            // 24 images/s suffisent ; en pause hors écran / avec « réduire les animations » (tracé complet, fixe).
            TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion || scenePhase == .background)) { context in
                if reduceMotion {
                    staticTrack(size: geo.size)
                } else {
                    let frame = runner.step(now: context.date.timeIntervalSinceReferenceDate, size: geo.size, points: points, period: fast ? 2.5 : 8 / 1.2)
                    Canvas { ctx, _ in draw(frame, in: &ctx) }
                }
            }
        }
    }

    private func staticTrack(size: CGSize) -> some View {
        Canvas { ctx, _ in
            guard let poly = HomeTrackPoly(points, in: size) else { return }
            let path = poly.path(from: 0, length: poly.length)
            ctx.stroke(path, with: .color(tint.opacity(0.18)), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
            ctx.stroke(path, with: .color(tint.opacity(0.30)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }

    private func draw(_ f: HomeTrackRunner.Frame, in ctx: inout GraphicsContext) {
        func layout(_ path: Path, _ alpha: Double) {
            ctx.stroke(path, with: .color(tint.opacity(0.18 * alpha)), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
            ctx.stroke(path, with: .color(tint.opacity(0.30 * alpha)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        if let o = f.oldTrail { layout(o.path, o.alpha) }
        layout(f.trail, 1)
        for seg in f.tail {
            ctx.stroke(seg.path, with: .color(tint.opacity(seg.alpha * f.ballAlpha)), style: StrokeStyle(lineWidth: seg.width, lineCap: .round, lineJoin: .round))
        }
        guard let head = f.ball, f.ballAlpha > 0 else { return }
        ctx.fill(Path(ellipseIn: CGRect(x: head.x - 9, y: head.y - 9, width: 18, height: 18)), with: .color(tint.opacity(0.28 * f.ballAlpha)))
        ctx.fill(Path(ellipseIn: CGRect(x: head.x - 3.5, y: head.y - 3.5, width: 7, height: 7)), with: .color(tint.opacity(f.ballAlpha)))
    }
}

/// Point « en direct » qui pulse.
private struct PulsingDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false
    var body: some View {
        Circle().fill(.green).frame(width: 7, height: 7)
            .overlay {
                Circle().stroke(.green.opacity(0.7), lineWidth: 1.5)
                    .scaleEffect(pulse ? 2.4 : 1).opacity(pulse ? 0 : 0.9)
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.3).repeatForever(autoreverses: false)) { pulse = true }
            }
    }
}

private extension View {
    /// Apparition douce au défilement : les blocs encore hors écran arrivent légèrement réduits et atténués.
    func scrollReveal() -> some View {
        scrollTransition(.animated(.easeOut(duration: 0.3)).threshold(.visible(0.15))) { content, phase in
            content.opacity(phase.isIdentity ? 1 : 0.35).scaleEffect(phase.isIdentity ? 1 : 0.97)
        }
    }
    /// Animation d'ouverture de l'app : la carte arrive floue et agrandie, puis se pose.
    @ViewBuilder func intro(_ visible: Bool, _ reduceMotion: Bool, delay: Double, from offset: CGFloat, blurred: Bool = true) -> some View {
        let animation: Animation = reduceMotion ? .easeOut(duration: 0.3) : .spring(response: 0.75, dampingFraction: 0.82).delay(delay)
        let moved = scaleEffect(visible || reduceMotion ? 1 : 1.08)
            .offset(y: visible || reduceMotion ? 0 : offset)
            .opacity(visible ? 1 : 0)
        if blurred { moved.blur(radius: visible || reduceMotion ? 0 : 16).animation(animation, value: visible) }
        else { moved.animation(animation, value: visible) }
    }
}

/// Apparition en cascade : chaque tuile monte et se dépose avec un petit rebond, l'une après l'autre.
private struct HomeTileStagger: ViewModifier {
    let visible: Bool, reduceMotion: Bool, order: Double
    func body(content: Content) -> some View {
        content
            .opacity(visible ? 1 : 0)
            .offset(y: visible || reduceMotion ? 0 : 46)
            .scaleEffect(visible || reduceMotion ? 1 : 0.9, anchor: .bottom)
            .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.68).delay(0.65 + order * 0.12), value: visible)
    }
}

/// Le contenu qui monte vers la carte Grand Prix se floute progressivement sur la distance qui les séparait au repos (26 pt),
/// puis disparaît : rien ne réapparaît au-dessus du bord bas de la carte.
private struct HeroEdgeBlur: ViewModifier {
    let edge: CGFloat
    @State private var minY: CGFloat = .infinity
    private let band: CGFloat = 26, huge: CGFloat = 4000
    /// Dégradé vertical dont le bord (y = position du bord de la carte, en coordonnées locales) est à `o` : `top` au-dessus, `bottom` en dessous.
    private func ramp(_ o: CGFloat, top: Color, bottom: Color) -> some View {
        Color.clear.overlay(alignment: .topLeading) {
            VStack(spacing: 0) {
                top.frame(height: huge)
                LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom).frame(height: band)
                bottom.frame(height: huge)
            }
            .offset(y: o - huge)
        }
    }
    func body(content: Content) -> some View {
        let o = edge - minY // y du bord de la carte dans ce bloc
        let near = edge > 0 && o > -band
        content
            .overlay { if near { content.blur(radius: 9).mask(ramp(o, top: .black, bottom: .clear)) } }
            .mask { near ? AnyView(ramp(o, top: .clear, bottom: .black)) : AnyView(Color.black) }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { minY = $0 }
    }
}
private extension View {
    func heroEdgeBlur(_ edge: CGFloat) -> some View { modifier(HeroEdgeBlur(edge: edge)) }
}

private extension View {
    @ViewBuilder func homeVerticalBarProbe(_ active: Binding<Bool>) -> some View {
        if #available(iOS 27.1, *) { modifier(HomeVerticalBarProbe(active: active)) } else { self }
    }
}

@available(iOS 27.1, *)
private struct HomeVerticalBarProbe: ViewModifier {
    @Environment(\.appVerticalEdge) private var edge
    @Binding var active: Bool
    func body(content: Content) -> some View {
        content.onChange(of: edge, initial: true) { _, value in active = value != nil }
    }
}


/// Petit tracé de courbes (évolution de positions) : illustration de la tuile d'analyse.
private struct HomeLapChartArt: View {
    let tint: Color
    var body: some View {
        Canvas { context, size in
            let curves: [[CGFloat]] = [[0.8, 0.55, 0.62, 0.3, 0.38, 0.12], [0.3, 0.5, 0.28, 0.5, 0.6, 0.45], [0.55, 0.25, 0.7, 0.72, 0.5, 0.78]]
            for (index, points) in curves.enumerated() {
                var path = Path()
                for (i, y) in points.enumerated() {
                    let point = CGPoint(x: size.width * CGFloat(i) / CGFloat(points.count - 1), y: size.height * y)
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                context.stroke(path, with: .color(tint.opacity(index == 0 ? 0.9 : 0.35)),
                               style: StrokeStyle(lineWidth: index == 0 ? 3 : 2, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }
}
