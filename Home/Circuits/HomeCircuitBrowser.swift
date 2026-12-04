import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct FormuliveCircuitBrowser: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var circuitTitleSize: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var circuitDateSize: CGFloat = 12
    @State private var selectedID: FormuliveHomeCircuit.ID?
    @State private var openedCircuitID: FormuliveHomeCircuit.ID?
    @State private var isExpanded = true
    @State private var detailPage: HomeCircuitDetailPage = .results
    @State private var departingPage: HomeCircuitDetailPage?
    @State private var detailPageMotionID = 0
    @State private var lapInspector: HomeLapInspectorContent?
    @State private var bottomSafeArea: CGFloat = 0
    @State private var timelinePosition: CGFloat?
    @State private var settledPreviewID: String?
    @State private var previewMotion: PreviewMotion?
    @State private var previewTravel: CGFloat = 0
    @State private var timelineSampleTime: TimeInterval?
    @State private var timelineSpeed: Double = 0

    private struct PreviewMotion {
        let id = UUID()
        let from: FormuliveHomeCircuit
        let to: FormuliveHomeCircuit
        let forward: Bool
        let duration: Double
    }
    private let timelineWidth: CGFloat = 94
    private let previewHeight: CGFloat = 126
    private var detailPreviewHeight: CGFloat { detailPage.usesCompactPreview ? previewHeight / 2 : previewHeight }
    @Environment(\.displayScale) private var displayScale
    @State private var listTopY: CGFloat = 0
    @State private var rowsVisible = false
    @State private var listPosition: CGFloat = 0
    @State private var listScrolling = false
    @State private var dismissTick = 0
    @Environment(\.appIsInnerScreen) private var inner
    @AppStorage(AppPreferenceKey.analysisBlur) private var blurBackground = false

    @State private var loadedCircuits: [FormuliveHomeCircuit] = []
    @State private var loadError: String?
    @State private var isLoading = true
    @State private var showsLoadingIndicator = false
    @State private var loadAttempt = 0
    @Namespace private var circuitZoom

    @Binding var season: Int
    @Binding var lapChartEntrance: HomeLapChartEntrance
    let seasons: [Int]
    let suppliedCircuits: [FormuliveHomeCircuit]?
    let serverURL: URL
    var initialCircuitID: FormuliveHomeCircuit.ID? = nil
    let back: () -> Void
    let onLapReplay: (HomeLapReplayRequest) -> Void
    let onListVisibilityChanged: (Bool) -> Void

    private var circuits: [FormuliveHomeCircuit] { suppliedCircuits ?? loadedCircuits }

    private var selectedIndex: Int {
        circuits.firstIndex { $0.id == selectedID } ?? 0
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button(action: goBack) {
                    Image(systemName: "chevron.left")
                        .frame(width: 44, height: 44)
                        .modifier(HomeGlass(radius: 22))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Retour"))
                Text("Analyse des Grands Prix").font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer()
                Menu {
                    Picker("Saison", selection: $season.homeHapticSelection) {
                        ForEach(seasons, id: \.self) { year in
                            Text(String(year)).tag(year)
                        }
                    }
                } label: {
                    Label(String(season), systemImage: "chevron.down")
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline.monospacedDigit())
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .modifier(HomeGlass(radius: 22))
                }
                .tint(.white)
                .accessibilityLabel(Text("Saison \(String(season))"))

            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY + 8 } action: { listTopY = $0 }
            .zIndex(1)

            if let circuit = displayedCircuit {
                ZStack(alignment: .top) {
                    if let openedCircuitID,
                       let previous = circuits.first(where: { $0.id == openedCircuitID }) {
                        let visibleCircuit = isExpanded ? previous : circuit
                        VStack(spacing: 14) {
                            Group {
                                if isExpanded {
                                    preview(visibleCircuit, compact: detailPage.usesCompactPreview)
                                } else {
                                    scrollingPreview(visibleCircuit)
                                }
                            }
                            .padding(.leading, inner ? 0 : timelineWidth + 8)
                            .simultaneousGesture(DragGesture(minimumDistance: 26).onEnded(changeDetailPage))
                            .accessibilityAction(named: Text("Page suivante")) { moveDetailPage(by: 1) }
                            .accessibilityAction(named: Text("Page précédente")) { moveDetailPage(by: -1) }

                            HomeFIADecisionPanel(
                                circuit: previous, season: season, serverURL: serverURL,
                                fadeReach: 14 + previewHeight / 3, bottomSafeArea: bottomSafeArea,
                                detailPage: detailPage, departingPage: departingPage,
                                onPageSwipe: changeDetailPage,
                                onLapReplay: onLapReplay, lapChartEntrance: $lapChartEntrance,
                                lapInspector: $lapInspector
                            )
                                .id("\(serverURL)|\(season)|\(previous.id)")
                                .padding(.bottom, !isExpanded && detailPage == .decisions ? -bottomSafeArea : 0)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        // Écran intérieur du Duo : la frise passe dans la colonne de la barre latérale, à droite.
                        .overlay(alignment: inner ? .topTrailing : .topLeading) {
                            timeline.offset(x: inner ? timelineWidth + 6 : 0)
                        }
                        .blur(radius: isExpanded ? 4 : 0)
                        .overlay {
                            Color.black.opacity(isExpanded ? 0.42 : 0)
                                .allowsHitTesting(false)
                        }
                        .allowsHitTesting(!isExpanded)
                        .accessibilityHidden(isExpanded)
                        .transition(circuitPageTransition)
                    }
                    if isExpanded {
                        circuitList
                            .transition(.asymmetric(
                                insertion: .identity,
                                removal: reduceMotion ? .opacity : .offset(y: 30).combined(with: .opacity)
                            ))
                            .zIndex(1)
                    }
                }
            } else if let loadError {
                ContentUnavailableView {
                    Label("Chargement impossible", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Réessayer") {
                        HomeHaptics.selection()
                        loadAttempt += 1
                    }
                        .buttonStyle(.bordered)
                }
            } else if isLoading, suppliedCircuits == nil {
                Group {
                    if showsLoadingIndicator {
                        ProgressView("Chargement des circuits…")
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "Aucun circuit disponible",
                    systemImage: "flag.checkered"
                )
            }

        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomSafeArea = $0 }
        // Un toucher n'importe où ferme la bulle d'un pilote ; les voitures ignorent celui qui vient de les ouvrir.
        .environment(\.chartDismissTick, dismissTick)
        .simultaneousGesture(TapGesture().onEnded { dismissTick += 1 })
        .background {
            if openedCircuitID != nil {
                openedBackdrop
                    .transition(circuitPageTransition)
            }
        }
        .overlay(alignment: .trailing) { rightPageSwipeZone }
        .overlay(alignment: .bottom) { detailPagePicker }
        .overlay(alignment: .topTrailing) {
            if !isExpanded, detailPage == .lapTimes, let lapInspector {
                HomeLapInspectorBubble(content: lapInspector)
                    .id(lapInspector.axis)
                    .padding(.top, 8)
                    .padding(.trailing, 12)
                    .allowsHitTesting(false)
                    .transition(.identity)
            }
        }
        .onChange(of: detailPage) {
            if detailPage != .lapTimes { lapInspector = nil }
        }
        .task(id: detailPageMotionID) {
            guard departingPage != nil else { return }
            do { try await Task.sleep(for: .milliseconds(270)) }
            catch { return }
            guard !Task.isCancelled else { return }
            departingPage = nil
        }
        .onChange(of: openedCircuitID) { lapInspector = nil }
        .onChange(of: isExpanded) {
            if isExpanded { lapInspector = nil }
        }
        .onAppear {
            if openedCircuitID == nil, let initialCircuitID, circuits.contains(where: { $0.id == initialCircuitID }) {
                selectedID = initialCircuitID
                openedCircuitID = initialCircuitID
                isExpanded = false
            }
        }
        .task(id: loadAttempt) { await loadCircuits() }
        .task(id: isLoading && circuits.isEmpty && suppliedCircuits == nil) {
            showsLoadingIndicator = false
            guard isLoading, circuits.isEmpty, suppliedCircuits == nil else { return }
            do {
                try await Task.sleep(for: .seconds(1))
                try Task.checkCancellation()
                guard isLoading, circuits.isEmpty else { return }
                showsLoadingIndicator = true
            } catch {
                // The cache or server supplied a list before the delay elapsed.
            }
        }
        .onChange(of: isExpanded, initial: true) {
            onListVisibilityChanged(isExpanded && openedCircuitID == nil)
            if !isExpanded { rowsVisible = false }
            settledPreviewID = displayedCircuit?.id
            previewMotion = nil
        }
        .onChange(of: displayedCircuit?.id) { oldID, _ in
            movePreviewIfNeeded(previousID: oldID)
        }
        .task(id: previewMotion?.id) {
            guard let motion = previewMotion else { return }
            do {
                // Render the start positions before beginning the independent motion.
                try await Task.sleep(for: .milliseconds(20))
                withAnimation(.timingCurve(0.48, 0.08, 0.84, 0.44, duration: motion.duration)) {
                    previewTravel = 1
                }
                try await Task.sleep(for: .seconds(motion.duration))
            } catch { return }
            guard previewMotion?.id == motion.id else { return }
            settledPreviewID = motion.to.id
            previewMotion = nil
            movePreviewIfNeeded(previousID: motion.to.id)
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var detailPagePicker: some View {
        if !isExpanded, openedCircuitID != nil {
            HomeCircuitPagePicker(selected: detailPage, select: selectDetailPage)
                .offset(y: inner ? 26 : 0)
        }
    }

    @ViewBuilder
    private var rightPageSwipeZone: some View {
        if !isExpanded, detailPage == .lapTimes || detailPage == .trackPositions {
            Color.clear
                .frame(width: HomeLapTimesChart.pageSwipeEdge)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 26).onEnded(changeDetailPage))
                .padding(.top, 60)
                .accessibilityHidden(true)
        }
    }

    private var circuitPageTransition: AnyTransition { .opacity }

    private func goBack() {
        if isExpanded, let openedCircuitID {
            HomeHaptics.navigation()
            update {
                selectedID = openedCircuitID
                timelinePosition = nil
                isExpanded = false
            }
        } else if detailPage != .results {
            moveDetailPage(by: -1)
        } else {
            HomeHaptics.navigation()
            back()
        }
    }

    private func changeDetailPage(_ value: DragGesture.Value) {
        let distance = value.translation.width
        guard abs(distance) >= 44, abs(distance) > abs(value.translation.height) * 1.5 else { return }
        moveDetailPage(by: distance < 0 ? 1 : -1)
    }

    private func moveDetailPage(by step: Int) {
        guard let next = HomeCircuitDetailPage(rawValue: detailPage.rawValue + step) else { return }
        selectDetailPage(next)
    }

    private func selectDetailPage(_ next: HomeCircuitDetailPage) {
        guard !isExpanded, detailPage != next else { return }
        HomeHaptics.tick()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.26)) {
            departingPage = reduceMotion ? nil : detailPage
            detailPage = next
            detailPageMotionID += 1
        }
    }

    private func openCircuit(_ id: FormuliveHomeCircuit.ID) {
        HomeHaptics.navigation()
        update {
            selectedID = id
            openedCircuitID = id
            timelinePosition = nil
            isExpanded = false
        }
    }

    private func loadCircuits() async {
        guard suppliedCircuits == nil else { return }
        let requestedSeason = season
        let cache = HomeCircuitCatalogCache.shared
        showsLoadingIndicator = false
        isLoading = true
        loadError = nil
        defer {
            if !Task.isCancelled, season == requestedSeason { isLoading = false }
        }

        let cached = await cache.read(season: requestedSeason, serverURL: serverURL)
        guard !Task.isCancelled, season == requestedSeason else { return }
        if let cached, loadedCircuits.isEmpty {
            loadedCircuits = cached
        }

        do {
            let result = try await FormuliveFIACatalog.load(season: requestedSeason, serverURL: serverURL)
            try Task.checkCancellation()
            guard season == requestedSeason, !result.isEmpty else { return }
            if loadedCircuits != result {
                loadedCircuits = result
            }
            if cached != result {
                await cache.write(result, season: requestedSeason, serverURL: serverURL)
            }
        } catch {
            if !Task.isCancelled, season == requestedSeason, loadedCircuits.isEmpty {
                loadError = error.localizedDescription
            }
        }
    }

    private var openedBackdrop: HomeProfileBackdrop {
        let theme = HomeCountryTheme.theme(iso: circuits.first { $0.id == openedCircuitID }?.countryCode ?? "")
        return HomeProfileBackdrop(colour: theme.primary, second: theme.secondary, blur: blurBackground ? 14 : 0)
    }

    private func preview(_ circuit: FormuliveHomeCircuit, compact: Bool = false) -> some View {
        circuitCard(circuit, emphasis: 1, compact: compact)
            .background(.black, in: RoundedRectangle(cornerRadius: compact ? 18 : 26))
            .accessibilityElement(children: .combine)
    }

    private func circuitCard(_ circuit: FormuliveHomeCircuit, emphasis: CGFloat, compact: Bool = false) -> some View {
        let focus = emphasis * emphasis * (3 - 2 * emphasis)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: compact ? 2 : 4) {
                Text(circuit.title)
                    .font(HomeCountryTheme.theme(iso: circuit.countryCode)
                        .title(circuitTitleSize * (compact ? 0.94 : 1 + 0.22 * focus)))
                    .lineLimit(2)
                if let date = circuit.dateLabel {
                    Text(date)
                        .font(.system(size: circuitDateSize * (compact ? 0.9 : 1 + 0.12 * focus)))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            circuitOutline(circuit, lineWidth: 2 + focus)
                .frame(width: compact ? 58 : 62 + 48 * emphasis, height: compact ? 46 : 38 + 58 * emphasis)
                .accessibilityHidden(true)
        }
        .foregroundStyle(circuit.hasData ? Color.primary : Color.secondary)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: compact ? previewHeight / 2 : 66 + 60 * emphasis)
        .background { HomeCircuitCardBackdrop(circuit: circuit, radius: compact ? 18 : 16 + 10 * emphasis) }
        .modifier(HomeGlass(radius: compact ? 18 : 16 + 10 * emphasis))
        .contentShape(Rectangle())
    }

    private func circuitOutline(_ circuit: FormuliveHomeCircuit, lineWidth: CGFloat) -> some View {
        let outline = CircuitOutline(points: circuit.points)
        let stroke = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        let code = circuit.hasData ? circuit.countryCode : nil
        return ZStack {
            if let code {
                GeometryReader { geometry in
                    let area = CGRect(origin: .zero, size: geometry.size)
                    if let bands = flagBands(for: code) {
                        let bounds = outline.path(in: area).boundingRect.insetBy(
                            dx: -lineWidth / 2, dy: -lineWidth / 2)
                        if !bounds.isNull, bounds.width > 0, bounds.height > 0 {
                            let layout = bands.vertical ? AnyLayout(HStackLayout(spacing: 0))
                                : AnyLayout(VStackLayout(spacing: 0))
                            layout {
                                ForEach(bands.colors.indices, id: \.self) { index in
                                    Rectangle().fill(bands.colors[index])
                                }
                            }
                            .frame(width: bounds.width, height: bounds.height)
                            .position(x: bounds.midX, y: bounds.midY)
                        }
                    } else if let flag = flagSymbol(for: code) {
                        ZStack {
                            if code == "CN" { Color(red: 0.87, green: 0.16, blue: 0.06) }
                            Text(flag)
                                .font(.system(size: max(geometry.size.width * 1.2, geometry.size.height * 1.9)))
                                .fixedSize()
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                    }
                }
                .mask { outline.stroke(.white, style: stroke) }
            } else {
                outline.stroke(circuit.hasData ? Color.cyan : Color.gray, style: stroke)
            }
        }
    }

    private func flagBands(for code: String) -> (vertical: Bool, colors: [Color])? {
        let red = Color(red: 0.82, green: 0.03, blue: 0.10)
        let blue = Color(red: 0, green: 0.17, blue: 0.62)
        let green = Color(red: 0, green: 0.51, blue: 0.22)
        let gold = Color(red: 1, green: 0.82, blue: 0)
        switch code.uppercased() {
        case "IT": return (true, [green, .white, red])
        case "FR": return (true, [blue, .white, red])
        case "BE": return (true, [.black, gold, red])
        case "DE": return (false, [.black, red, gold])
        case "NL": return (false, [red, .white, blue])
        case "AT": return (false, [red, .white, red])
        case "HU": return (false, [red, .white, green])
        case "MC", "ID": return (false, [red, .white])
        case "PL": return (false, [.white, red])
        default: return nil
        }
    }

    private func flagSymbol(for code: String) -> String? {
        let letters = Array(code.uppercased().unicodeScalars)
        guard letters.count == 2, letters.allSatisfy({ (65...90).contains($0.value) }) else { return nil }
        return letters.compactMap { UnicodeScalar($0.value + 127397) }.map { String($0) }.joined()
    }

    @ViewBuilder private func listLayout<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if inner {
            LazyVGrid(columns: HomeInnerGrid.columns, spacing: HomeInnerGrid.spacing, content: content)
        } else {
            LazyVStack(spacing: 6, content: content)
        }
    }

    private var circuitList: some View {
        let pitch = HomeCircuitListSnap.pitch
        let position = min(max(0, listPosition), CGFloat(max(0, circuits.count - 1)))
        let fade = HomeListTopFade(displayScale: displayScale, available: listTopY)

        return GeometryReader { geometry in
            ScrollViewReader { scrollProxy in
                ScrollView {
                    listLayout {
                        ForEach(Array(circuits.enumerated()), id: \.element.id) { index, circuit in
                            let distance = CGFloat(index) - position
                            let emphasis = inner ? 1 : max(0, 1 - abs(distance))
                            let delay = Double(min(8, max(0, index - selectedIndex))) * 0.045
                            let isReturningCard = !inner && circuit.id == openedCircuitID
                                && index == selectedIndex && !rowsVisible && !reduceMotion
                            let cardWidth = isReturningCard
                                ? max(1, geometry.size.width - timelineWidth - 8) : geometry.size.width
                            Button {
                                openCircuit(circuit.id)
                            } label: {
                                circuitCard(circuit, emphasis: emphasis)
                                    .frame(width: inner ? nil : cardWidth)
                                    .matchedGeometryEffect(id: circuit.id, in: circuitZoom)
                                    .opacity(isReturningCard ? 0.58 : (rowsVisible || reduceMotion
                                        ? Double(0.78 + 0.22 * emphasis) : 0))
                                    .offset(y: rowsVisible || reduceMotion || isReturningCard ? 0 : 58)
                                    .animation(reduceMotion ? nil : .easeOut(duration: 0.38)
                                        .delay(delay), value: rowsVisible)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                            .buttonStyle(.plain)
                            .modifier(fade)
                            .id(circuit.id)
                        }
                    }
                    .padding(.bottom, inner ? 24 : max(24, geometry.size.height - fade.overlap - previewHeight))
                }
                .contentMargins(.top, fade.overlap, for: .scrollContent)
                .coordinateSpace(name: HomeListTopFade.space)
                .mask(alignment: .top) { fade.visibilityMask }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(HomeCircuitListSnap(count: inner ? 0 : circuits.count))
                .onScrollPhaseChange { _, phase in listScrolling = phase != .idle }
                .onScrollGeometryChange(for: CGFloat.self) {
                    ($0.contentOffset.y + $0.contentInsets.top) / pitch
                } action: { _, value in
                    listPosition = value
                    guard rowsVisible, !inner, !circuits.isEmpty else { return }
                    let index = min(max(0, Int(value.rounded())), circuits.count - 1)
                    selectedID = circuits[index].id
                }
                .task(id: circuits.map(\.id)) {
                    rowsVisible = false
                    if let selectedID, timelinePosition == nil, !listScrolling {
                        listPosition = CGFloat(selectedIndex)
                        scrollProxy.scrollTo(selectedID, anchor: .top)
                    }
                    // Let the loaded rows commit their initial hidden state.
                    do { try await Task.sleep(for: .milliseconds(65)) }
                    catch { return }
                    guard !Task.isCancelled else { return }
                    rowsVisible = true
                }
            }
        }
        .padding(.top, -fade.overlap)
    }

    private var displayedCircuit: FormuliveHomeCircuit? {
        let index = timelinePosition.map { Int($0.rounded()) } ?? selectedIndex
        return circuits.indices.contains(index) ? circuits[index] : nil
    }

    private func movePreviewIfNeeded(previousID: String?) {
        guard !isExpanded, !reduceMotion, previewMotion == nil,
              let next = displayedCircuit,
              let from = circuits.firstIndex(where: { $0.id == (settledPreviewID ?? previousID) }),
              let to = circuits.firstIndex(where: { $0.id == next.id }), from != to else { return }
        previewTravel = 0
        let speedMultiplier = max(1, timelineSpeed / 2)
        let duration = max(0.12, 0.32 / speedMultiplier)
        previewMotion = PreviewMotion(from: circuits[from], to: next, forward: to > from,
                                      duration: duration)
    }

    @ViewBuilder
    private func scrollingPreview(_ circuit: FormuliveHomeCircuit) -> some View {
        if let motion = previewMotion {
            let fadeHeight: CGFloat = 80
            let travel = previewTravel
            let outgoingDistance = detailPreviewHeight + fadeHeight
            ZStack(alignment: .top) {
                if motion.forward {
                    preview(motion.to, compact: detailPage.usesCompactPreview)
                        .scaleEffect(0.85 + 0.15 * travel)
                        .opacity(Double(travel))
                    preview(motion.from, compact: detailPage.usesCompactPreview)
                        .offset(y: -travel * outgoingDistance)
                        .opacity(Double(1 - travel))
                } else {
                    preview(motion.from, compact: detailPage.usesCompactPreview)
                        .scaleEffect(1 - 0.15 * travel)
                        .opacity(Double(1 - travel))
                    preview(motion.to, compact: detailPage.usesCompactPreview)
                        .offset(y: -(1 - travel) * outgoingDistance)
                        .opacity(Double(travel))
                }
            }
            .frame(height: detailPreviewHeight)
            .frame(height: detailPreviewHeight + fadeHeight, alignment: .bottom)
            .mask(alignment: .bottom) {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                        .frame(height: fadeHeight)
                    Color.white.frame(height: detailPreviewHeight)
                }
            }
            .padding(.top, -fadeHeight)
            .accessibilityHidden(true)
        } else {
            preview(circuit, compact: detailPage.usesCompactPreview)
                .matchedGeometryEffect(id: circuit.id, in: circuitZoom)
        }
    }

    private func updateTimelinePosition(_ position: CGFloat?) {
        guard let position else {
            timelinePosition = nil
            timelineSampleTime = nil
            timelineSpeed = 0
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let previous = timelinePosition, let time = timelineSampleTime, now - time >= 0.004 {
            let speed = Double(abs(position - previous)) / (now - time)
            timelineSpeed = 0.35 * timelineSpeed + 0.65 * speed
        }
        timelineSampleTime = now
        timelinePosition = position
    }

    private var timeline: some View {
        HomeCircuitTimeline(
            events: circuits,
            selection: Binding(
                get: { selectedID ?? circuits.first?.id },
                set: { id in
                    guard !isExpanded, let id else { return }
                    selectedID = id
                    openedCircuitID = id
                }
            ),
            restingHeight: detailPreviewHeight,
            onScrollPositionChanged: { position in
                guard !isExpanded else { return }
                updateTimelinePosition(position)
            },
            onTap: {
                if let circuit = displayedCircuit,
                   let index = circuits.firstIndex(where: { $0.id == circuit.id }) {
                    HomeHaptics.navigation()
                    // Insert the list at its initial narrow width. Its row animation
                    // starts after layout, independently of the page's geometry match.
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        rowsVisible = false
                        openedCircuitID = circuit.id
                        selectedID = circuit.id
                        listPosition = CGFloat(index)
                        updateTimelinePosition(nil)
                        isExpanded = true
                    }
                }
            }
        )
        .frame(width: timelineWidth)
    }

    private func update(_ action: () -> Void) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.86), action)
    }
}

struct CircuitOutline: Shape {
    let points: [CGPoint]

    func path(in rect: CGRect) -> Path {
        let valid = points.filter { $0.x.isFinite && $0.y.isFinite }
        guard let first = valid.first, valid.count > 1 else { return Path() }
        let minX = valid.map(\.x).min() ?? first.x
        let maxX = valid.map(\.x).max() ?? first.x
        let minY = valid.map(\.y).min() ?? first.y
        let maxY = valid.map(\.y).max() ?? first.y
        let bounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let area = rect.insetBy(dx: 4, dy: 4)
        let scale = min(area.width / max(bounds.width, .ulpOfOne),
                        area.height / max(bounds.height, .ulpOfOne))
        func project(_ point: CGPoint) -> CGPoint {
            CGPoint(x: area.midX + (point.x - bounds.midX) * scale,
                    y: area.midY + (point.y - bounds.midY) * scale)
        }
        return Path { path in
            path.move(to: project(first))
            for point in valid.dropFirst() { path.addLine(to: project(point)) }
            path.closeSubpath()
        }
    }
}

actor HomeCircuitCatalogCache {
    static let shared = HomeCircuitCatalogCache()

    func read(season: Int, serverURL: URL) -> [FormuliveHomeCircuit]? {
        guard let file = fileURL(season: season, serverURL: serverURL),
              let data = try? Data(contentsOf: file),
              let circuits = try? JSONDecoder().decode([FormuliveHomeCircuit].self, from: data),
              !circuits.isEmpty else { return nil }
        return circuits
    }

    func write(_ circuits: [FormuliveHomeCircuit], season: Int, serverURL: URL) {
        guard !Task.isCancelled, !circuits.isEmpty,
              let file = fileURL(season: season, serverURL: serverURL) else { return }
        do {
            let data = try JSONEncoder().encode(circuits)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            // The current list remains usable when local storage is unavailable.
        }
    }

    private func fileURL(season: Int, serverURL: URL) -> URL? {
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let serverKey = SHA256.hash(data: Data(serverURL.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return directory?.appendingPathComponent("FormuliveCircuitCatalog-v1", isDirectory: true)
            .appendingPathComponent("\(serverKey)-\(season).json")
    }
}
