import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeFIADecisionPanel: View {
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
    @State private var qualiPart = 1
    @Namespace private var chipSpace
    @State private var gridSessionKey: Int?
    @State private var tyreArchive = HomeTyreEvolutionCard.Cache()
    @State private var hasOpenedTyreChart = false
    @State private var positionsZoomed = false
    @State private var positionMode = HomePositionChartMode.position
    @State private var positionTimelineBounds: CGRect?
    @State private var resultsChartBounds: CGRect?
    @State private var showPositionCatalogLoading = false
    @State private var lapChartZoomed = false
    @State private var swipeWidth: CGFloat = 0
    @State private var lapChartAxisBounds: [HomeLapInspectorContent.Axis: CGRect] = [:]
    static let swipeSpace = "home-race-control-swipe"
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
                appReportError("Session catalogue : \(error)")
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
        if detailPage == .results, resultsChartBounds?.contains(value.startLocation) == true { return }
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
        } else if let key = gridSessionKey, let race = chartSessions.first(where: { $0.sessionKey == key }) {
            ScrollView {
                HomeGridChart(session: race, serverURL: serverURL, bounds: $resultsChartBounds)
                    .modifier(HomeCircuitFooterClearance())
            }
            .scrollClipDisabled()
        } else if let archived = chartSession {
            ScrollView {
                HomeSessionResultsCard(session: archived, serverURL: serverURL, eventTitle: circuit.title,
                                       documents: result?.documents ?? [],
                                       phase: archived.isQualifying ? qualiPart : nil, onLapReplay: onLapReplay,
                                       chartBounds: $resultsChartBounds)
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
            GlassEffectContainer(spacing: 6) {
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
                    if detailPage == .results {
                        resultChips(options)
                    } else {
                        ForEach(options, id: \.sessionKey) { archived in
                            filterButton(archived.filter.rawValue, session: archived.filter)
                        }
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
    }

    /// Page Résultats : la qualification sélectionnée se déploie en Q1 / Q2 / Q3 (le meilleur temps d'un pilote
    /// n'est pas forcément en Q3), et une puce « Grille » précède chaque course et sprint.
    @ViewBuilder
    private func resultChips(_ options: [HomeSessionArchive.Session]) -> some View {
        ForEach(options, id: \.sessionKey) { archived in
            if archived.usesFinishOrder { gridChip(archived) }
            if archived.isQualifying, gridSessionKey == nil, chartSession?.sessionKey == archived.sessionKey {
                ForEach(1...3, id: \.self) { part in
                    chip("\(archived.filter == .sprintQualifying ? "SQ" : "Q")\(part)",
                         id: part == 1 ? archived.filter.rawValue : "\(archived.filter.rawValue)\(part)",
                         selected: qualiPart == part) {
                        qualiPart = part
                    }
                }
            } else {
                filterButton(archived.filter.rawValue, session: archived.filter)
            }
        }
    }

    private func gridChip(_ race: HomeSessionArchive.Session) -> some View {
        chip(race.filter == .sprint ? "Grille sprint" : "Grille", id: "grid\(race.sessionKey)",
             selected: gridSessionKey == race.sessionKey) {
            gridSessionKey = race.sessionKey
        }
    }

    private func chip(_ title: String, id: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            if !selected { HomeHaptics.selection() }
            withAnimation(.smooth(duration: 0.4)) { action() }
        } label: {
            Text(LocalizedStringKey(title))
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .glassEffect(selected ? .regular.tint(.white.opacity(0.28)).interactive() : .regular.interactive(),
                             in: Capsule())
                .glassEffectID(id, in: chipSpace)
                .glassEffectTransition(.matchedGeometry)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func tyreFilterButton(_ title: String, session option: API.Session?) -> some View {
        let selected = option == nil ? selectedTyreSessions.first?.isPractice == true
            : selectedTyreSessions.first?.filter == option
        return Button {
            if !selected { HomeHaptics.selection() }
            withAnimation(.smooth(duration: 0.4)) { tyreChartSession = option }
        } label: {
            Text(LocalizedStringKey(title))
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .glassEffect(selected ? .regular.tint(.white.opacity(0.28)).interactive() : .regular.interactive(),
                             in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func filterButton(_ title: String, session option: API.Session?) -> some View {
        let selectedArchive = detailPage == .trackPositions ? positionSession : chartSession
        let selected = showsDecisionsPage ? session == option
            : selectedArchive?.filter == option && !(detailPage == .results && gridSessionKey != nil)
        return Button {
            if !selected { HomeHaptics.selection() }
            withAnimation(.smooth(duration: 0.4)) {
                if showsDecisionsPage { session = option }
                else {
                    lapChartSession = option
                    gridSessionKey = nil
                    if option == .qualifying || option == .sprintQualifying, !selected { qualiPart = 1 }
                }
            }
        } label: {
            Text(LocalizedStringKey(title))
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .glassEffect(selected ? .regular.tint(.white.opacity(0.28)).interactive() : .regular.interactive(),
                             in: Capsule())
                .glassEffectID(title, in: chipSpace)
                .glassEffectTransition(.matchedGeometry)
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

struct HomeFIAScrollBlur: ViewModifier {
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

struct HomeFIAScrollSurfaceFade: ViewModifier {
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

struct HomeFIADecisionDisclosureStyle: DisclosureGroupStyle {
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
