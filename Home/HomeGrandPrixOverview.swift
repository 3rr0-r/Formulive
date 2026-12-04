import SwiftUI

/// Ce que l'aperçu reprend de la carte touchée : course, habillage, position et rayon de départ.
struct HomeOverviewRequest {
    let race: HomeSeasonSnapshot.Race
    let season: Int
    let content: HomeHeroContent
    let dates: String
    let theme: HomeCountryTheme
    let track: [CGPoint]
    let frame: CGRect
    let radius: CGFloat
    let compact: Double
}

func homeSessionName(_ name: String, locale: Locale) -> String {
    switch name {
    case "Practice 1": return String(localized: "Essais libres 1", locale: locale)
    case "Practice 2": return String(localized: "Essais libres 2", locale: locale)
    case "Practice 3": return String(localized: "Essais libres 3", locale: locale)
    case "Qualifying": return String(localized: "Qualifications", locale: locale)
    case "Sprint Qualifying", "Sprint Shootout": return String(localized: "Qualifications sprint", locale: locale)
    case "Sprint": return String(localized: "Sprint", locale: locale)
    case "Race": return String(localized: "Course", locale: locale)
    default: return name
    }
}

/// Compte à rebours en tuiles (jours, heures, minutes, secondes).
struct HomeCountdown: View {
    let start: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let s = max(0, Int(start.timeIntervalSince(context.date)))
            HStack(spacing: 8) {
                if s >= 86_400 { unit(s / 86_400, "j") }
                unit(s % 86_400 / 3600, "h"); unit(s % 3600 / 60, "min"); unit(s % 60, "s")
            }
        }
    }

    private func unit(_ value: Int, _ label: LocalizedStringKey) -> some View {
        VStack(spacing: 1) {
            Text(String(format: "%02d", value)).font(.system(.title3, design: .monospaced, weight: .bold))
                .contentTransition(.numericText(countsDown: true))
            Text(label).font(.caption2).foregroundStyle(.white.opacity(0.6))
        }
        .frame(minWidth: 44).padding(.vertical, 6)
        .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Fuseau des circuits de la saison (clé : `circuit_id` de circuitinfos.json).
/// shortcut: table fixe, le serveur ne donne pas le fuseau ; un circuit absent n'affiche que l'heure de l'utilisateur.
enum HomeCircuitZone {
    private static let identifiers = [
        "melbourne": "Australia/Melbourne", "shanghai": "Asia/Shanghai", "suzuka": "Asia/Tokyo", "miami": "America/New_York",
        "montreal": "America/Toronto", "monaco": "Europe/Monaco", "catalunya": "Europe/Madrid", "spielberg": "Europe/Vienna",
        "silverstone": "Europe/London", "spa-francorchamps": "Europe/Brussels", "hungaroring": "Europe/Budapest",
        "zandvoort": "Europe/Amsterdam", "monza": "Europe/Rome", "madring": "Europe/Madrid", "baku": "Asia/Baku",
        "sepang": "Asia/Kuala_Lumpur", "marina-bay": "Asia/Singapore", "austin": "America/Chicago",
        "mexico-city": "America/Mexico_City", "interlagos": "America/Sao_Paulo", "las-vegas": "America/Los_Angeles",
        "lusail": "Asia/Qatar", "yas-marina": "Asia/Dubai",
    ]
    static func zone(for circuitID: String?) -> TimeZone? {
        circuitID.flatMap { identifiers[$0] }.flatMap(TimeZone.init(identifier:))
    }
    /// Fiche du circuit : la course de la saison datée à moins de deux jours du départ.
    static func record(for race: Date, season: Int, in collection: CircuitFactsCollection) -> CircuitFactsRecord? {
        guard collection.season == season else { return nil }
        let day = Date.ISO8601FormatStyle().year().month().day()
        return collection.circuits.first { record in
            guard let raw = record.raceDate2026, let date = try? day.parse(raw) else { return false }
            return abs(date.timeIntervalSince(race)) < 2 * 86_400
        }
    }
}

/// Aperçu du Grand Prix : la carte de l'accueil s'étend à tout l'écran, puis programme, météo, circuit et documents FIA.
struct HomeGrandPrixOverview: View {
    let request: HomeOverviewRequest
    let serverURL: URL
    let openCircuit: () -> Void
    let close: () -> Void

    private enum Load { case loading, done, failed }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) var locale
    @State private var expanded = false
    @State private var thickness = 0.15
    @State private var facts: CircuitFactsRecord?
    @State private var forecasts: [Date: M3DWeatherFrame.Value] = [:]
    @State private var weather = Load.loading
    @State private var documents: HomeFIADecisions.Preview?
    @State private var documentsState = Load.loading
    @State private var retry = 0

    private var race: HomeSeasonSnapshot.Race { request.race }
    private var sessions: [HomeSeasonSnapshot.WeekendSession] {
        race.sessions.isEmpty ? [.init(name: "Race", start: race.start)] : race.sessions
    }
    private var upcoming: [HomeSeasonSnapshot.WeekendSession] { sessions.filter { $0.end > Date() } }
    private var circuitZone: TimeZone? { HomeCircuitZone.zone(for: facts?.circuitID) }

    var body: some View {
        GeometryReader { outer in
            let insets = outer.safeAreaInsets
            GeometryReader { geometry in
                let screen = geometry.frame(in: .global)
                let card = expanded ? CGRect(origin: .zero, size: geometry.size)
                    : request.frame.offsetBy(dx: -screen.minX, dy: -screen.minY)
                ScrollView {
                    VStack(spacing: 16) {
                        header(width: card.width, height: expanded ? insets.top + 330 : card.height, top: insets.top)
                        Group {
                            scheduleCard
                            if !upcoming.isEmpty { weatherCard }
                            if let facts { circuitCard(facts) }
                            documentsCards
                            openButton
                        }
                        .frame(maxWidth: 660)
                        .padding(.horizontal, 20)
                        .frame(width: geometry.size.width)
                        .opacity(expanded ? 1 : 0)
                        .offset(y: expanded ? 0 : 90)
                    }
                    .padding(.bottom, insets.bottom + 90)
                }
                .scrollIndicators(.hidden)
                .scrollDisabled(!expanded)
                // largeur fixe centrée sur la carte : le contenu se découvre sans être recomposé
                .frame(width: geometry.size.width, height: geometry.size.height)
                .frame(width: card.width, height: card.height, alignment: .top)
                .background { Color.black; HomeAmbient(theme: request.theme).opacity(expanded ? 0.8 : 0) }
                .clipShape(RoundedRectangle(cornerRadius: expanded ? 0 : request.radius, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    closeButton.padding(.top, insets.top + 6).padding(.trailing, 16 + insets.trailing)
                        .opacity(expanded ? 1 : 0)
                }
                .position(x: card.midX, y: card.midY)
            }
            .ignoresSafeArea()
        }
        .foregroundStyle(.white)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { dismiss() }
        .onAppear {
            guard !reduceMotion else { expanded = true; return }
            withAnimation(.spring(response: 0.62, dampingFraction: 0.84)) { expanded = true }
            // les tuiles de verre s'épaississent pendant l'ouverture, puis s'éclaircissent
            withAnimation(.easeOut(duration: 0.3)) { thickness = 1 }
            withAnimation(.easeInOut(duration: 1.5).delay(0.4)) { thickness = 0.15 }
        }
        .task(id: retry) { await load() }
    }

    private func dismiss() {
        HomeHaptics.navigation()
        guard !reduceMotion else { close(); return }
        withAnimation(.spring(response: 0.5, dampingFraction: 0.9)) { expanded = false; thickness = 0.15 } completion: { close() }
    }

    private var closeButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(Text("Fermer"))
    }

    // MARK: - En-tête

    private func header(width: CGFloat, height: CGFloat, top: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            HomeGlassHero(content: request.content, direction: 1, scroll: 0, compact: expanded ? 0 : request.compact,
                          drop: expanded ? top + 6 : 0, startAmount: 0.15, thickness: thickness)
            HomeTrackBackdrop(theme: request.theme, track: request.track).padding(.top, expanded ? top : 0)
            VStack(alignment: .leading, spacing: 10) {
                if let next = upcoming.first {
                    Text(verbatim: homeSessionName(next.name, locale: locale)).font(.footnote.weight(.semibold))
                    if next.start <= Date() { Text("En cours").font(.footnote.weight(.bold)).foregroundStyle(.green) }
                    else { HomeCountdown(start: next.start) }
                }
                Text(verbatim: request.dates).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.85))
            }
            .padding(22)
            .opacity(expanded ? 1 : 0)
        }
        .frame(width: width, height: height)
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 32, bottomTrailingRadius: 32, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: - Programme

    /// Ce que la case de gauche affiche à tour de rôle, pour toutes les séances en même temps.
    private enum ScheduleInfo: CaseIterable { case localTime, forecast, wind, countdown }
    private static let infoDuration: TimeInterval = 4

    private var scheduleInfos: [ScheduleInfo] {
        ScheduleInfo.allCases.filter { info in
            switch info {
            case .localTime: circuitZone != nil
            case .forecast: upcoming.contains { forecasts[$0.start]?.temperature != nil }
            case .wind: upcoming.contains { forecasts[$0.start]?.wind != nil }
            case .countdown: sessions.contains { $0.start > Date() }
            }
        }
    }

    private var scheduleCard: some View {
        TimelineView(.periodic(from: .now, by: Self.infoDuration)) { context in
            let infos = scheduleInfos
            let info = infos.isEmpty ? nil
                : infos[Int(context.date.timeIntervalSinceReferenceDate / Self.infoDuration) % infos.count]
            section {
                if let info {
                    HStack {
                        Spacer()
                        infoHeader(info).id(info).transition(.opacity)
                        Color.clear.frame(width: Self.columnWidth, height: 1)
                    }
                }
                ForEach(sessions, id: \.start) { session in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: homeSessionName(session.name, locale: locale)).font(.subheadline.weight(.semibold))
                            if session.start <= Date() {
                                if session.end > Date() { Text("En cours").font(.caption2.weight(.bold)).foregroundStyle(.green) }
                                else { Text("Terminée").font(.caption2).foregroundStyle(.secondary) }
                            }
                        }
                        Spacer(minLength: 6)
                        if let info { infoColumn(info, session).foregroundStyle(.secondary).id(info).transition(.opacity) }
                        timeColumn(session.start, AppTimeZone.current)
                    }
                    .opacity(session.end > Date() ? 1 : 0.55)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: spokenSession(session)))
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: info)
        }
    }

    private static let columnWidth: CGFloat = 88

    private func infoHeader(_ info: ScheduleInfo) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Group {
                switch info {
                case .localTime: Text("Sur place")
                case .forecast: Text("Météo")
                case .wind: Text("Vent")
                case .countdown: Text("Départ")
                }
            }
            .font(.caption.weight(.semibold))
            Group {
                switch info {
                case .localTime: Text(verbatim: circuitZone.map(utcOffset) ?? "")
                case .forecast: Text("Prévision")
                case .wind: Text(verbatim: distanceUnit.speedSymbol)
                case .countdown: Text("Compte à rebours")
                }
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .frame(width: Self.columnWidth, alignment: .trailing)
    }

    @ViewBuilder private func infoColumn(_ info: ScheduleInfo, _ session: HomeSeasonSnapshot.WeekendSession) -> some View {
        let value = session.end > Date() ? forecasts[session.start] : nil
        switch info {
        case .localTime:
            if let circuitZone { timeColumn(session.start, circuitZone) }
        case .forecast:
            valueColumn(value?.temperature.map { temperatureUnit.temperatureLabel(Double($0)) },
                        value.map { rainText($0.rain ?? 0) })
        case .wind:
            valueColumn(value?.wind.map { distanceUnit.speedText(Double(hypot($0.x, $0.y)) * 3.6) },
                        // u vers l'est, v vers le nord : la flèche montre où va le vent
                        arrow: value?.wind.map { Double(atan2($0.x, $0.y)) })
        case .countdown:
            valueColumn(session.start > Date() ? relativeStart(session.start) : nil)
        }
    }

    private func valueColumn(_ value: String?, _ detail: String? = nil, arrow: Double? = nil) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(verbatim: value ?? "—").font(.subheadline.weight(.semibold))
            if let detail { Text(verbatim: detail).font(.caption2) }
            if let arrow { Image(systemName: "arrow.up").font(.caption2).rotationEffect(.radians(arrow)) }
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        .frame(width: Self.columnWidth, alignment: .trailing)
    }

    private func relativeStart(_ date: Date) -> String {
        var style = Date.RelativeFormatStyle(presentation: .numeric, unitsStyle: .narrow)
        style.locale = locale
        return date.formatted(style)
    }

    private func rainText(_ rain: Float) -> String {
        rain >= 0.1 ? String(format: "%.1f mm/h", locale: locale, rain) : String(localized: "Sec", locale: locale)
    }

    /// VoiceOver lit toutes les informations d'un coup, sans dépendre de celle affichée.
    private func spokenSession(_ session: HomeSeasonSnapshot.WeekendSession) -> String {
        let style = Date.FormatStyle(locale: locale, timeZone: AppTimeZone.current).weekday(.wide).hour().minute()
        var parts = [homeSessionName(session.name, locale: locale), session.start.formatted(style)]
        if let circuitZone {
            var local = style; local.timeZone = circuitZone
            parts.append(String(localized: "Sur place", locale: locale) + " " + session.start.formatted(local))
        }
        if session.end > Date(), let value = forecasts[session.start] {
            if let temperature = value.temperature { parts.append(temperatureUnit.temperatureLabel(Double(temperature))) }
            parts.append(rainText(value.rain ?? 0))
            if let wind = value.wind {
                parts.append("\(distanceUnit.speedText(Double(hypot(wind.x, wind.y)) * 3.6)) \(distanceUnit.speedSymbol)")
            }
        }
        if session.start > Date() { parts.append(relativeStart(session.start)) }
        return parts.joined(separator: ", ")
    }

    private func utcOffset(_ zone: TimeZone) -> String {
        let minutes = zone.secondsFromGMT(for: race.start) / 60
        return "UTC" + (minutes < 0 ? "−" : "+") + "\(abs(minutes) / 60)" + (minutes % 60 == 0 ? "" : String(format: ":%02d", abs(minutes) % 60))
    }

    private func timeColumn(_ date: Date, _ zone: TimeZone) -> some View {
        let style = Date.FormatStyle(locale: locale, timeZone: zone)
        return VStack(alignment: .trailing, spacing: 1) {
            Text(verbatim: date.formatted(style.hour().minute())).font(.subheadline.weight(.semibold)).monospacedDigit()
            Text(verbatim: date.formatted(style.weekday(.abbreviated).day())).font(.caption2)
        }
        .frame(width: Self.columnWidth, alignment: .trailing)
    }

    private var temperatureUnit: AppTemperatureUnit {
        AppTemperatureUnit(rawValue: UserDefaults.standard.string(forKey: AppPreferenceKey.temperature) ?? "") ?? .celsius
    }
    private var distanceUnit: AppDistanceUnit {
        AppDistanceUnit(rawValue: UserDefaults.standard.string(forKey: AppPreferenceKey.distance) ?? "") ?? .kilometres
    }

    // MARK: - Météo

    private var weatherCard: some View {
        section("Météo prévue", "cloud.sun.fill") {
            if !forecasts.isEmpty {
                ForEach(upcoming.filter { forecasts[$0.start] != nil }, id: \.start) { session in
                    weatherRow(session, forecasts[session.start]!)
                }
                Text("Open-Meteo · prévision d'un modèle numérique à l'heure du départ de chaque séance.")
                    .font(.caption2).foregroundStyle(.secondary)
            } else if weather == .loading {
                ProgressView().frame(maxWidth: .infinity)
            } else if weather == .failed {
                failure("Prévisions indisponibles.")
            } else {
                note("Les prévisions apparaissent dans les quinze jours qui précèdent la séance.")
            }
        }
    }

    private func weatherRow(_ session: HomeSeasonSnapshot.WeekendSession, _ value: M3DWeatherFrame.Value) -> some View {
        let temperature = temperatureUnit, distance = distanceUnit
        let rain = value.rain ?? 0
        return HStack(spacing: 10) {
            Image(systemName: rain >= 0.1 ? "cloud.rain.fill" : "umbrella")
                .foregroundStyle(rain >= 0.1 ? .cyan : .secondary).frame(width: 22)
            Text(verbatim: homeSessionName(session.name, locale: locale)).font(.subheadline.weight(.semibold)).lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text(verbatim: value.temperature.map { temperature.temperatureLabel(Double($0)) } ?? "—")
                    .font(.subheadline.weight(.bold))
                HStack(spacing: 4) {
                    if rain >= 0.1 { Text(verbatim: String(format: "%.1f mm/h", locale: locale, rain)) }
                    else { Text("Sec") }
                    if let wind = value.wind {
                        Text(verbatim: "· \(distance.speedText(Double(hypot(wind.x, wind.y)) * 3.6)) \(distance.speedSymbol)")
                        // u vers l'est, v vers le nord : la flèche montre où va le vent
                        Image(systemName: "arrow.up").rotationEffect(.radians(Double(atan2(wind.x, wind.y))))
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Circuit

    private func circuitCard(_ facts: CircuitFactsRecord) -> some View {
        let distance = distanceUnit
        let winner = facts.winners?.filter { $0.year < request.season }.max { $0.year < $1.year }
        let pole = facts.poles?.filter { $0.year < request.season }.max { $0.year < $1.year }
        return section("Circuit", "point.topleft.down.to.point.bottomright.curvepath") {
            Text(verbatim: facts.fullName ?? facts.circuit).font(.subheadline.weight(.semibold))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: 3), spacing: 12) {
                metric("Longueur", distance.distanceLabel(facts.lengthKm))
                metric("Tours", facts.raceLaps.map(String.init) ?? "—")
                metric("Virages", facts.turns.map(String.init) ?? "—")
                metric("Distance", distance.distanceLabel(facts.raceDistanceKm))
                metric("Premier GP", facts.firstGP.map(String.init) ?? "—")
                if let direction = facts.direction {
                    metric("Sens", direction == "CLOCKWISE" ? String(localized: "Horaire", locale: locale)
                           : String(localized: "Antihoraire", locale: locale))
                }
            }
            if let record = facts.lapRecord, let time = record.lapTime {
                line("Record du tour", [lapTime(time), record.pilot, record.year.map(String.init)])
            }
            if let winner { line("Dernier vainqueur", [winner.pilotName, winner.constructor, String(winner.year)]) }
            if let pole { line("Dernière pole", [pole.pilotName, pole.lapTime.map(lapTime), String(pole.year)]) }
        }
    }

    private func lapTime(_ seconds: Double) -> String {
        String(format: "%d:%06.3f", Int(seconds) / 60, seconds.truncatingRemainder(dividingBy: 60))
    }

    // MARK: - Documents FIA

    @ViewBuilder private var documentsCards: some View {
        if let documents, !documents.isEmpty {
            documentPanels(documents)
        } else {
            section("Documents FIA", "doc.text.fill") {
                if documentsState == .loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if documentsState == .failed || documents?.failed == true {
                    failure("Documents indisponibles.")
                } else {
                    note("Rien n'est encore publié. La FIA met ses documents en ligne dans les jours qui précèdent le week-end.")
                }
            }
        }
    }

    // MARK: - Pièces communes

    private var openButton: some View {
        Button {
            openCircuit()
            close()
        } label: {
            Label("Ouvrir le circuit", systemImage: "flag.checkered")
                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
        }
        .buttonStyle(.glassProminent)
        .tint(request.theme.primary)
    }

    func section(_ title: LocalizedStringKey? = nil, _ symbol: String = "",
                         @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Label(title, systemImage: symbol).font(.footnote.weight(.semibold))
                    .foregroundStyle(request.theme.primary.mix(with: .white, by: 0.55))
                    .accessibilityAddTraits(.isHeader)
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(HomeGlass(radius: 26))
    }

    private func metric(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: value).font(.subheadline.weight(.bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder func line(_ title: LocalizedStringKey, _ parts: [String?]) -> some View {
        let value = parts.compactMap { $0 }.joined(separator: " · ")
        if !value.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: value).font(.subheadline.weight(.semibold)).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
        }
    }

    func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary)
    }

    func failure(_ text: LocalizedStringKey) -> some View {
        HStack {
            note(text)
            Spacer()
            Button("Réessayer") { retry += 1 }.buttonStyle(.glass)
        }
    }

    // MARK: - Chargement

    private func load() async {
        // l'ouverture se joue d'abord : le décodage de la fiche ne doit pas la faire saccader
        try? await Task.sleep(for: .milliseconds(650))
        guard !Task.isCancelled else { return }
        if facts == nil, let collection = try? CircuitFactsLoader.load() {
            facts = HomeCircuitZone.record(for: race.start, season: request.season, in: collection)
        }
        async let forecast: Void = loadWeather()
        await loadDocuments()
        await forecast
    }

    private func loadWeather() async {
        weather = .loading
        let limit = Date().addingTimeInterval(15 * 86_400)
        let targets = upcoming.filter { $0.start < limit }
        guard !targets.isEmpty, let longitude = facts?.longitude, let latitude = facts?.latitude,
              let location = try? M3DSolarLocation(originLonLat: [longitude, latitude]) else { weather = .done; return }
        var fields: [M3DWeatherField] = []
        do {
            for session in targets {
                // un champ couvre la veille, le jour et le lendemain : une ou deux requêtes par week-end
                if !fields.contains(where: { $0.contains(session.start) }) {
                    fields.append(try await M3DWeatherHTTP.shared.load(location: location, date: session.start, radius: 3000))
                }
                if let frame = fields.compactMap({ $0.frame(at: session.start) }).first {
                    forecasts[session.start] = frame.sample(east: 0, north: 0)
                }
            }
            weather = .done
        } catch {
            if !Task.isCancelled { weather = .failed }
        }
    }

    private func loadDocuments() async {
        documentsState = .loading
        do {
            documents = try await HomeFIADecisions.preview(
                season: request.season, serverURL: serverURL,
                title: race.name ?? "\(race.country) Grand Prix", folder: race.event)
            documentsState = .done
        } catch {
            if !Task.isCancelled { documentsState = .failed }
        }
    }
}
