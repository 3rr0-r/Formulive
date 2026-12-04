import SwiftUI
import ThinkingOrbsKit

// One switch for both modes. A parent can also pass showsTimeline: false to
// F1TechnicalView, or change that parameter dynamically with its own state.
nonisolated enum TechnicalTimelineSettings {
    static let isVisible = true
    static let width: CGFloat = 88
    // 0 = top, 1 = bottom; 1/3 places the wave two thirds up from the bottom.
    static let focusFraction: CGFloat = 1.0 / 3.0
    static let minorBarsBetweenEvents = 5
    static let tickPitch: CGFloat = 12
    static let waveRadius: CGFloat = 64
    static let idleDelay: TimeInterval = 2
    static var eventPitch: CGFloat { tickPitch * CGFloat(minorBarsBetweenEvents + 1) }
}

@MainActor struct TechnicalPULoadingMark: View {
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        ThinkingOrb(state: .working, size: .px20, theme: .dark,
                    paused: scenePhase == .background, displaySize: 16)
            .frame(width: 16, height: 16)
            .allowsHitTesting(false)
            .accessibilityLabel(TechnicalL10n.string("Loading GP data"))
    }
}

// Offsets are multiples of eventPitch because the first and last GP have enough
// empty space to reach the same focus position as every intermediate GP.
nonisolated private struct TechnicalTimelineSnap: ScrollTargetBehavior {
    let count: Int
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let pitch = TechnicalTimelineSettings.eventPitch
        target.rect.origin.y = min(CGFloat(max(0, count - 1)) * pitch,
                                   max(0, (target.rect.origin.y / pitch).rounded() * pitch))
    }
}

nonisolated private struct TechnicalTimelineTouchTarget: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.midY - 22, width: rect.width, height: 44))
    }
}

@MainActor struct TechnicalPUTimeline: View {
    @ObservedObject var state: TechnicalPUInventoryState
    @ObservedObject var entrance: TechnicalPageEntrance = .shared
    let teamColor: Color
    var showsCarUpdates = false
    var isToolbarCompact = false
    var isReversed = false
    var onFrameChanged: (CGRect) -> Void = { _ in }
    var onPreviewChanged: (Int) -> Void = { _ in }
    var onScrollOffsetChanged: (CGFloat) -> Void = { _ in }
    var onCondensedChanged: (Bool) -> Void = { _ in }
    var onFocusChanged: (CGFloat) -> Void = { _ in }
    var onScrollActivityChanged: (Bool) -> Void = { _ in }
    var displayedEventID: String? = nil
    var dataLoading = false
    var dataError: String? = nil
    var controlY: CGFloat? = nil
    var powerUnitControlY: CGFloat? = nil
    var dismissalToken = 0
    var onInteractionChanged: (Bool) -> Void = { _ in }
    @State private var scrollOffset: CGFloat = 0
    @State private var hapticFingerScrolling = false
    @State private var userScrolling = false
    @State private var isCondensed = true
    @State private var collapseTask: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase

    private var previewIndex: Int {
        guard !state.events.isEmpty else { return 0 }
        return min(state.events.count - 1, max(0,
            Int((scrollOffset / TechnicalTimelineSettings.eventPitch).rounded())))
    }
    private var previewID: String? {
        if userScrolling, state.events.indices.contains(previewIndex) { return state.events[previewIndex].id }
        return state.selectedEventID
    }
    private var loading: Bool {
        state.isCalendarLoading || (showsCarUpdates ? dataLoading : state.isLoading)
    }

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            let baseFocus = controlY ?? height * TechnicalTimelineSettings.focusFraction
            let puFocus = powerUnitControlY ?? baseFocus
            let progress = isToolbarCompact ? CGFloat(state.progress) : 0
            let focusY = min(height - 6, max(6, baseFocus + (puFocus - baseFocus) * progress))
            let halfTick = TechnicalTimelineSettings.tickPitch / 2
            let anchor = UnitPoint(x: 0, y: max(0, min(1, (focusY - halfTick)
                                                    / max(1, height - halfTick * 2))))
            ZStack(alignment: .topLeading) {
                if state.events.isEmpty {
                    if loading { TechnicalPULoadingMark().padding(.top, focusY - 8) }
                    else {
                        Text(TechnicalL10n.string("No GP"))
                            .font(.caption2).foregroundStyle(.secondary)
                            .padding(.top, focusY)
                    }
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            VStack(alignment: .leading, spacing: 0) {
                                Color.clear.frame(height: max(0, baseFocus - halfTick))
                                ForEach(Array(state.events.enumerated()), id: \.element.id) { index, event in
                                    entry(event, focusY: focusY) {
                                        beginInteraction()
                                        scheduleCollapse()
                                        userScrolling = false
                                        if state.selectedEventID == event.id {
                                            withAnimation(.easeInOut(duration: 0.30)) {
                                                proxy.scrollTo(event.id, anchor: anchor)
                                            }
                                        } else { state.selectedEventID = event.id }
                                    }
                                    .id(event.id)
                                    .onGeometryChange(for: CGFloat.self) { geometry in
                                        geometry.frame(in: .named("technical-timeline-wave")).midY
                                    } action: { _, midY in
                                        // Le viewport natif peut appliquer des marges internes.
                                        // Mesurer la graduation évite de les confondre avec un scroll.
                                        if isToolbarCompact, index == 0 {
                                            scrollOffset = focusY - midY
                                        }
                                    }
                                    if index < state.events.count - 1 {
                                        ForEach(0..<TechnicalTimelineSettings.minorBarsBetweenEvents, id: \.self) { _ in
                                            tick(major: false, focusY: focusY)
                                                .frame(height: TechnicalTimelineSettings.tickPitch)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                }
                                Color.clear.frame(height: max(0, height - min(baseFocus, puFocus) - halfTick))
                            }
                        }.appScrollHaptics(axis: .vertical)
                        .frame(width: 44)
                        .scrollIndicators(.hidden)
                        .scrollTargetBehavior(TechnicalTimelineSnap(count: state.events.count))
                        .coordinateSpace(name: "technical-timeline-wave")
                        .onScrollGeometryChange(for: CGFloat.self) { geo in geo.contentOffset.y } action: { _, value in
                            if !isToolbarCompact { scrollOffset = value }
                        }
                        .onScrollPhaseChange { _, phase in
                            hapticFingerScrolling = phase == .interacting
                            // Un alignement programmatique ne masque pas le nom.
                            // Seul un geste (et son inertie) prévisualise d'autres GP.
                            onScrollActivityChanged(phase == .tracking || phase == .interacting
                                                    || (phase == .decelerating && userScrolling))
                            if phase == .tracking || phase == .interacting {
                                beginInteraction()
                                userScrolling = true
                            }
                            // Start at finger release, retaining native inertia. An idle
                            // callback must not restart this same two-second countdown.
                            if phase == .decelerating { scheduleCollapse() }
                            if phase == .idle, userScrolling {
                                userScrolling = false
                                if state.events.indices.contains(previewIndex) {
                                    // Commit once the native scroll inertia/snap settles. This
                                    // avoids fetching every GP crossed during a fast swipe.
                                    state.selectedEventID = state.events[previewIndex].id
                                }
                            }
                            if phase == .idle { scheduleCollapse() }
                        }
                        .task(id: state.events.map(\.id)) {
                            guard let id = state.selectedEventID else { return }
                            await Task.yield()
                            guard !Task.isCancelled else { return }
                            // Aligne d'abord le GP dans la position de repos.
                            // Aucun déploiement de la frise au chargement.
                            var transaction = Transaction(animation: nil)
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { proxy.scrollTo(id, anchor: anchor) }
                            entrance.markTimelineReady()
                        }
                        .onChange(of: state.selectedEventID) { _, id in
                            guard let id, !userScrolling else { return }
                            if !entrance.hasStarted {
                                var transaction = Transaction(animation: nil)
                                transaction.disablesAnimations = true
                                withTransaction(transaction) { proxy.scrollTo(id, anchor: anchor) }
                                entrance.markTimelineReady()
                            } else {
                                withAnimation(.easeInOut(duration: 0.30)) { proxy.scrollTo(id, anchor: anchor) }
                            }
                        }
                        .onChange(of: focusY) { _, _ in
                            guard isToolbarCompact, !userScrolling, let id = state.selectedEventID else { return }
                            // Seul le foyer monte : le cadre et les espaces du contenu
                            // restent fixes. Le scroll aligne le même GP sur ce foyer.
                            // La progression PU fournit déjà les étapes de l'animation.
                            var transaction = Transaction(animation: nil)
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { proxy.scrollTo(id, anchor: anchor) }
                        }
                        .onChange(of: height) { _, _ in
                            if let id = state.selectedEventID, !userScrolling { proxy.scrollTo(id, anchor: anchor) }
                        }
                    }
                    .frame(width: geometry.size.width, alignment: .leading)
                    .overlay(alignment: .topLeading) {
                        if !isToolbarCompact {
                            labels(focusY: focusY, height: height, width: geometry.size.width)
                                .allowsHitTesting(false)
                        }
                    }
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0),
                            .init(color: .white, location: 0.07), .init(color: .white, location: 0.93),
                            .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                    }
                    .mask {
                        let reach = TechnicalTimelineSettings.eventPitch + TechnicalTimelineSettings.tickPitch * 1.5
                        let feather = TechnicalTimelineSettings.tickPitch * 1.5 / (reach * 2)
                        ZStack {
                            Color.white.opacity(isCondensed ? 0 : 1)
                            LinearGradient(stops: [.init(color: .clear, location: 0),
                                .init(color: .white, location: feather),
                                .init(color: .white, location: 1 - feather),
                                .init(color: .clear, location: 1)],
                                startPoint: .top, endPoint: .bottom)
                                .frame(height: reach * 2)
                                .position(x: geometry.size.width / 2, y: baseFocus)
                                .opacity(isCondensed ? 1 : 0)
                        }
                    }
                }
                if loading, !state.events.isEmpty {
                    TechnicalPULoadingMark().frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.top, 4)
                } else if let error = state.calendarError ?? (showsCarUpdates ? dataError : state.error) {
                    Image(systemName: "icloud.slash").font(.caption2).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 4)
                        .accessibilityLabel(error)
                }
            }
            .onChange(of: focusY, initial: true) { _, value in onFocusChanged(value) }
        }
        .scaleEffect(x: isReversed ? -1 : 1, y: 1)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onFrameChanged($0) }
        .onChange(of: previewIndex, initial: true) { old, index in
            if old != index, hapticFingerScrolling { AppHaptics.shared.play(.snap) }
            onPreviewChanged(index)
        }
        .onChange(of: scrollOffset, initial: true) { _, offset in onScrollOffsetChanged(offset) }
        .onChange(of: isCondensed, initial: true) { _, value in onCondensedChanged(value) }
        .allowsHitTesting(entrance.isComplete)
        .accessibilityElement(children: .contain)
        .onAppear {
            isCondensed = true
            onInteractionChanged(false)
        }
        .onDisappear {
            collapseTask?.cancel(); collapseTask = nil
            onInteractionChanged(false)
            onScrollActivityChanged(false)
        }
        .onChange(of: dismissalToken) { _, _ in collapseNow() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                isCondensed = true
                onInteractionChanged(false)
            }
            else {
                collapseTask?.cancel(); collapseTask = nil
                onInteractionChanged(false)
            }
        }
        .accessibilityLabel(TechnicalL10n.string("Grand Prix timeline"))
        .accessibilityAdjustableAction { direction in
            guard entrance.isComplete, !state.events.isEmpty else { return }
            beginInteraction()
            scheduleCollapse()
            let current = state.events.firstIndex { $0.id == state.selectedEventID } ?? 0
            let next = min(state.events.count - 1, max(0, current + (direction == .increment ? 1 : -1)))
            state.selectedEventID = state.events[next].id
        }
    }

    private func reveal() {
        collapseTask?.cancel()
        collapseTask = nil
        withAnimation(.easeOut(duration: 0.18)) { isCondensed = false }
    }

    private func beginInteraction() {
        reveal()
        onInteractionChanged(true)
    }

    private func collapseNow() {
        collapseTask?.cancel()
        collapseTask = nil
        withAnimation(.easeInOut(duration: 0.35)) { isCondensed = true }
        onInteractionChanged(false)
    }

    private func scheduleCollapse() {
        guard collapseTask == nil, !isCondensed, scenePhase != .background else { return }
        collapseTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(TechnicalTimelineSettings.idleDelay)) }
            catch { return }
            guard !Task.isCancelled else { return }
            collapseNow()
        }
    }

    private func tick(major: Bool, focusY: CGFloat) -> some View {
        let elapsed = entrance.elapsed
        let reach = TechnicalTimelineSettings.eventPitch + TechnicalTimelineSettings.tickPitch * 1.5
        let firstVisibleY = max(0, focusY - reach)
        return Capsule().fill(major ? Color.white : Color.white.opacity(0.48))
            .frame(width: major ? 17 : 10, height: major ? 2 : 1)
            .visualEffect { content, proxy in
                let distance = abs(proxy.frame(in: .named("technical-timeline-wave")).midY - focusY)
                let normalized = min(1, distance / TechnicalTimelineSettings.waveRadius)
                let wave = pow(cos(normalized * .pi / 2), 2)
                let y = proxy.frame(in: .named("technical-timeline-wave")).midY
                let order = max(0, ((y - firstVisibleY) / TechnicalTimelineSettings.tickPitch).rounded())
                let reveal = TechnicalEntranceTiming.tickProgress(elapsed: elapsed, index: order)
                return content.scaleEffect(x: 1 + wave * (major ? 1.35 : 1.8), y: 1, anchor: .leading)
                    .offset(x: -44 * (1 - reveal))
                    .opacity(Double(0.42 + wave * 0.58) * Double(reveal))
            }
    }

    private func labels(focusY: CGFloat, height: CGFloat, width: CGFloat) -> some View {
        let reach = TechnicalTimelineSettings.eventPitch + TechnicalTimelineSettings.tickPitch * 1.5
        let firstVisibleY = max(0, focusY - reach)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(state.events.enumerated()), id: \.element.id) { index, event in
                let y = focusY + CGFloat(index) * TechnicalTimelineSettings.eventPitch - scrollOffset
                let distance = abs(y - focusY)
                let expansion = max(0, 1 - distance / (TechnicalTimelineSettings.tickPitch * 2))
                let selected = previewID == event.id
                let order = max(0, ((y - firstVisibleY) / TechnicalTimelineSettings.tickPitch).rounded())
                let labelReveal = TechnicalEntranceTiming.labelProgress(elapsed: entrance.elapsed, index: order)
                if y > -24 && y < height + 24 {
                    ZStack(alignment: .leading) {
                        Text(event.displayCode)
                            .font(.system(size: 10, weight: .medium, design: .rounded)).tracking(0.7)
                            .foregroundStyle(.secondary)
                            .opacity(Double(1 - expansion))
                        Text(event.displayTitle)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .opacity(Double(expansion))
                    }
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .frame(width: max(1, width - 44), height: 24, alignment: .leading)
                    .overlay(alignment: .topLeading) {
                        if let date = TechnicalPUServerDocument.calendarDate(event.asOfDate) {
                            Text(date, format: .dateTime.day().month(.abbreviated).year())
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).opacity(Double(expansion))
                                .offset(y: 24)
                        }
                    }
                    .position(x: 44 + max(1, width - 44) / 2, y: y)
                    .opacity((isCondensed && !selected ? 0 : 1) * labelReveal)
                    .accessibilityHidden(true)
                }
            }
        }
    }

    private func entry(_ event: TechnicalPUTimelineEvent, focusY: CGFloat,
                       onSelect: @escaping () -> Void) -> some View {
        let selected = previewID == event.id
        let date = TechnicalPUServerDocument.calendarDate(event.asOfDate)
        return Button(action: { AppHaptics.shared.play(.selection); onSelect() }) {
            tick(major: true, focusY: focusY)
                .frame(width: 44, alignment: .leading)
            .frame(height: TechnicalTimelineSettings.tickPitch)
            .contentShape(TechnicalTimelineTouchTarget())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(event.displayTitle)
        .accessibilityValue((selected ? TechnicalL10n.string("Selected. ") : "")
                            + (date?.formatted(.dateTime.day().month(.abbreviated).year().locale(TechnicalL10n.locale)) ?? event.asOfDate))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

}
