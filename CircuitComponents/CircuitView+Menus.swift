// CircuitView+Menus.swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit
import QuartzCore

private nonisolated struct CircuitMenuEntry: Equatable, Sendable {
    let id: String
    let title: String
    let compactTitle: String
}

/// Le bouton visible est le véritable bouton source du menu natif.
/// La sélection est appliquée après la fermeture de la liste.
@MainActor
private final class CircuitSelectionMenuButton: UIButton, AppMenuDefersCollapse {
    private var entries: [CircuitMenuEntry] = []
    private var selectedID: String?
    private var needsMenuRefresh = true
    private var menuActive = false
    private var requestedEnabled = true
    private var pendingID: String?
    private var selectedAt: CFTimeInterval?
    private var onPreview: ((CircuitMenuEntry?) -> Void)?
    private var onSelection: ((String) async -> Void)?
    private var interactionCoordinator: AppMenuInteractionCoordinator?
    private var interactionToken: UUID?
    private var selectionTask: Task<Void, Never>?
    private struct Appearance: Equatable {
        let title: String
        let systemImage: String?
    }
    private var appliedAppearance: Appearance?
    private var fixedForegroundImage: UIImage?

    func configure(entries: [CircuitMenuEntry], selectedID: String?, enabled: Bool,
                   title: String, systemImage: String?, accessibilityTitle: String,
                   interactions: AppMenuInteractionCoordinator,
                   onPreview: @escaping (CircuitMenuEntry?) -> Void,
                   onSelection: @escaping (String) async -> Void) {
        self.onPreview = onPreview
        self.onSelection = onSelection
        interactionCoordinator = interactions
        requestedEnabled = enabled
        // Le blocage est fonctionnel, sans passer le verre dans l'état
        // visuel disabled ni remplacer l'icône par un indicateur.
        updateInteractionAccessibility()
        accessibilityLabel = accessibilityTitle
        if self.entries != entries || self.selectedID != selectedID {
            self.entries = entries
            self.selectedID = selectedID
            needsMenuRefresh = true
        }
        if !menuActive {
            configureAppearance(title: title, systemImage: systemImage)
        }
        refreshMenuIfClosed()
    }

    private func configureAppearance(title: String, systemImage: String?) {
        let appearance = Appearance(title: title, systemImage: systemImage)
        guard appearance != appliedAppearance else { return }
        appliedAppearance = appearance
        var config: UIButton.Configuration
        if let existing = configuration { config = existing }
        else if #available(iOS 26.0, *) { config = .glass() }
        else { config = .gray() }
        config.cornerStyle = .capsule
        config.baseForegroundColor = .white
        config.imageColorTransformer = UIConfigurationColorTransformer { _ in .white }
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 13, bottom: 0, trailing: 13)
        config.title = title
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var updated = attributes
            updated.font = .systemFont(ofSize: 14, weight: .semibold)
            updated.foregroundColor = .white
            return updated
        }
        if let systemImage {
            // Le verre peut recolorer une SF Symbol template malgré tintColor.
            // Cette image contient directement les pixels blancs du symbole.
            let symbolConfiguration = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            if let symbol = UIImage(systemName: systemImage, withConfiguration: symbolConfiguration) {
                let renderer = UIGraphicsImageRenderer(size: symbol.size)
                fixedForegroundImage = renderer.image { _ in
                    symbol.withTintColor(.white, renderingMode: .alwaysOriginal)
                        .draw(in: CGRect(origin: .zero, size: symbol.size))
                }.withRenderingMode(.alwaysOriginal)
            } else {
                fixedForegroundImage = nil
            }
            config.image = fixedForegroundImage
            config.imagePadding = 7
        } else {
            fixedForegroundImage = nil
            config.image = nil
        }
        config.showsActivityIndicator = false
        tintColor = .white
        tintAdjustmentMode = .normal
        UIView.performWithoutAnimation {
            configuration = config
        }
        titleLabel?.lineBreakMode = .byTruncatingTail
        showsMenuAsPrimaryAction = true
        changesSelectionAsPrimaryAction = true
        preferredMenuElementOrder = .fixed
        invalidateIntrinsicContentSize()
    }

    override func updateConfiguration() {
        super.updateConfiguration()
        restoreForegroundImage()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        restoreForegroundImage()
    }

    private func restoreForegroundImage() {
        guard let fixedForegroundImage, let imageView else { return }
        imageView.tintColor = .white
        if imageView.image !== fixedForegroundImage {
            imageView.image = fixedForegroundImage
        }
    }

    private var canOpenMenu: Bool {
        requestedEnabled && selectionTask == nil
    }

    private func updateInteractionAccessibility() {
        if canOpenMenu { accessibilityTraits.remove(.notEnabled) }
        else { accessibilityTraits.insert(.notEnabled) }
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard canOpenMenu else { return false }
        return super.beginTracking(touch, with: event)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard canOpenMenu else { return nil }
        return super.contextMenuInteraction(interaction, configurationForMenuAtLocation: location)
    }

    private func refreshMenuIfClosed() {
        guard !menuActive, selectionTask == nil, needsMenuRefresh else { return }
        let span = CircuitPerformanceDiagnostics.shared.begin("CircuitNativeMenuBuild")
        defer { CircuitPerformanceDiagnostics.shared.end(span) }
        menu = UIMenu(options: .singleSelection, children: entries.map { entry in
            UIAction(title: entry.title, state: entry.id == selectedID ? .on : .off) { [weak self] _ in
                self?.recordSelection(entry.id)
            }
        })
        needsMenuRefresh = false
    }

    private func beginInteractionIfNeeded() {
        guard interactionToken == nil, let interactionCoordinator else { return }
        interactionToken = interactionCoordinator.beginInteraction()
    }

    private func endInteraction() {
        guard let token = interactionToken else { return }
        interactionToken = nil
        interactionCoordinator?.endInteraction(token)
    }

    private func recordSelection(_ id: String) {
        AppHaptics.shared.play(.menuSelection)
        guard id != selectedID, pendingID == nil, selectionTask == nil else { return }
        beginInteractionIfNeeded()
        pendingID = id
        selectedAt = CACurrentMediaTime()
        CircuitPerformanceDiagnostics.shared.noteTransition("CircuitMenuSelection", expectedDuration: 3)
        onPreview?(entries.first { $0.id == id })
        CircuitPerformanceDiagnostics.shared.log("CIRCUIT_MENU event=action target=\(id)")
        if !menuActive { deliverSelectionIfPossible() }
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
        willDisplayMenuFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?) {
        AppHaptics.shared.play(.menuOpen)
        beginInteractionIfNeeded()
        menuActive = true
        CircuitPerformanceDiagnostics.shared.noteTransition("CircuitMenuOpen", expectedDuration: 1)
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        CircuitPerformanceDiagnostics.shared.log("CIRCUIT_MENU event=opened")
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
        willEndFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        CircuitPerformanceDiagnostics.shared.log("CIRCUIT_MENU event=closing")
        if let animator {
            animator.addCompletion { [weak self] in self?.finishDismissal() }
        } else {
            finishDismissal()
        }
    }

    private func finishDismissal() {
        menuActive = false
        CircuitPerformanceDiagnostics.shared.log("CIRCUIT_MENU event=closed")
        if pendingID != nil {
            deliverSelectionIfPossible()
        } else if selectionTask == nil {
            onPreview?(nil)
            refreshMenuIfClosed()
            endInteraction()
        }
    }

    private func deliverSelectionIfPossible() {
        guard !menuActive, selectionTask == nil, let id = pendingID else { return }
        pendingID = nil
        guard window != nil, requestedEnabled else {
            selectedAt = nil
            onPreview?(nil)
            endInteraction()
            return
        }
        let elapsed = selectedAt.map { (CACurrentMediaTime() - $0) * 1000 } ?? 0
        selectedAt = nil
        CircuitPerformanceDiagnostics.shared.log(String(format:
            "CIRCUIT_MENU event=commit afterAction=%.1fms target=%@", elapsed, id))
        let selection = onSelection
        selectionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Attend le retour de transitionToCircuit avant de libérer le repli.
            await selection?(id)
            self.selectionTask = nil
            self.updateInteractionAccessibility()
            self.onPreview?(nil)
            self.refreshMenuIfClosed()
            self.endInteraction()
        }
        updateInteractionAccessibility()
    }

    func invalidateSelection() {
        selectionTask?.cancel()
        selectionTask = nil
        onPreview = nil
        onSelection = nil
        pendingID = nil
        selectedAt = nil
        endInteraction()
    }
}

private struct CircuitDeferredSelectionMenu: UIViewRepresentable {
    let entries: [CircuitMenuEntry]
    let selectedID: String?
    let enabled: Bool
    let title: String
    let systemImage: String?
    let accessibilityTitle: String
    let interactions: AppMenuInteractionCoordinator
    let onPreview: (CircuitMenuEntry?) -> Void
    let onSelection: (String) async -> Void

    func makeUIView(context: Context) -> CircuitSelectionMenuButton {
        let button = CircuitSelectionMenuButton(type: .system)
        button.isAccessibilityElement = true
        return button
    }

    func updateUIView(_ button: CircuitSelectionMenuButton, context: Context) {
        button.configure(entries: entries, selectedID: selectedID, enabled: enabled,
            title: title, systemImage: systemImage, accessibilityTitle: accessibilityTitle,
            interactions: interactions, onPreview: onPreview, onSelection: onSelection)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: CircuitSelectionMenuButton,
                     context: Context) -> CGSize? {
        let intrinsicWidth = max(44, uiView.intrinsicContentSize.width)
        return CGSize(width: min(intrinsicWidth, proposal.width ?? intrinsicWidth), height: 44)
    }

    static func dismantleUIView(_ button: CircuitSelectionMenuButton, coordinator: Void) {
        button.invalidateSelection()
    }
}

private struct CircuitSelectionControl: View {
    @Environment(AppMenuInteractionCoordinator.self) private var interactions
    let entries: [CircuitMenuEntry]
    let selectedID: String?
    let title: String
    let enabled: Bool
    let systemImage: String?
    let accessibilityTitle: String
    let onWillSelect: (String?) -> Void
    let onSelection: (String) async -> Void
    @State private var preview: CircuitMenuEntry?

    var body: some View {
        let displayedTitle = preview?.compactTitle ?? title
        CircuitDeferredSelectionMenu(entries: entries, selectedID: selectedID, enabled: enabled,
            title: CircuitL10n.text(displayedTitle), systemImage: systemImage,
            accessibilityTitle: accessibilityTitle, interactions: interactions,
            onPreview: { entry in
                preview = entry
                onWillSelect(entry?.id)
            }, onSelection: onSelection)
        .frame(height: 44)
        .onChange(of: selectedID) { _, _ in preview = nil }
        .onDisappear { preview = nil }
    }
}

extension CircuitView {
    var circuitMenu: some View {
        CircuitSelectionControl(entries: preparedCircuitMenuEntries,
            selectedID: selectedCircuitID, title: selectedCircuitTitle,
            enabled: !isCircuitTransitioning, systemImage: "map",
            accessibilityTitle: CircuitL10n.format("Circuit: %@", selectedCircuitTitle),
            onWillSelect: { id in
                guard isCircuitPageVisible, scenePhase != .background, !isCircuitTransitioning else { return }
                if let id { beginCircuitExitPreview(id) }
                else { cancelCircuitExitPreview() }
            }, onSelection: { id in
                guard isCircuitPageVisible, scenePhase != .background,
                      id != selectedCircuitID, !isCircuitTransitioning,
                      let circuit = availableCircuits.first(where: { circuitIdentifier($0) == id }) else {
                    cancelCircuitExitPreview()
                    return
                }
                circuitSwitchTask?.cancel()
                let task = Task { @MainActor in await transitionToCircuit(circuit) }
                circuitSwitchTask = task
                await withTaskCancellationHandler {
                    await task.value
                } onCancel: {
                    task.cancel()
                }
            })
    }

    var circuitYearMenu: some View {
        CircuitSelectionControl(entries: circuitBrowsingYears.map { year in
            CircuitMenuEntry(id: String(year), title: String(year), compactTitle: String(year))
        }, selectedID: String(circuitBrowsingYear), title: String(circuitBrowsingYear),
           enabled: !isCircuitTransitioning, systemImage: nil,
           accessibilityTitle: CircuitL10n.text("Year"), onWillSelect: { _ in },
           onSelection: { id in
            guard let year = Int(id), year != circuitBrowsingYear else { return }
            cancelCircuitDataLoads()
            selectedCircuitSessionKey = nil
            circuitBrowsingYear = year
        })
    }

    @MainActor
    func cancelPlaybackLoads() {
        playbackRequestScope?.cancel()
        playbackRequestScope = nil
    }

    @MainActor
    func cancelCircuitDataLoads() {
        gridPresentation.scope?.cancel()
        cancelPlaybackLoads()
        catalogRequestScope?.cancel()
        catalogRequestScope = nil
    }

    @MainActor
    func selectCircuitSession(_ key: Int?) {
        guard key != selectedCircuitSessionKey || gridPresentation.session != nil else { return }
        gridPresentation.clear()
        cancelPlaybackLoads()
        selectedCircuitSessionKey = key
    }

    @ViewBuilder
    var sessionProgressBadge: some View {
        if let session = selectedCircuitSession {
            TimelineView(.animation(minimumInterval: 0.2,
                paused: scenePhase == .background || !isSessionPlaying || isScrubbingSession)) { timeline in
                let caption = sessionProgressCaption(for: session, at: timeline.date)
                if !caption.isEmpty {
                Text(verbatim: CircuitL10n.text(caption))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .modifier(CircuitControlGlass(shape: Capsule()))
                    .accessibilityLabel(CircuitL10n.text(caption))
                }
            }
        }
    }

    func sessionProgressCaption(for session: CircuitSessionOption, at now: Date) -> String {
        let span = CircuitPerformanceDiagnostics.shared.begin("SessionProgressBadge")
        defer { CircuitPerformanceDiagnostics.shared.end(span) }
        let cursor = visiblePlaybackDate(at: now)
        let race = session.isRace
        if race {
            let knownCurrent = sessionProgress.last { event in
                guard event.current_lap != nil, let date = CircuitSessionOption.parseDate(event.date), let cursor else { return false }
                return date <= cursor
            }?.current_lap
            let current = knownCurrent ?? cursor.map { lapCounterHistory.lap(at: $0.timeIntervalSince1970) } ?? 0
            let knownTotal = sessionProgress.last { event in
                guard (event.total_laps ?? 0) > 0, let date = CircuitSessionOption.parseDate(event.date), let cursor else { return false }
                return date <= cursor
            }?.total_laps ?? sessionProgress.first { ($0.total_laps ?? 0) > 0 }?.total_laps
            let total = knownTotal ?? (!isSessionLive(session, at: now) && lapCounterHistory.maximum > 0 ? lapCounterHistory.maximum : nil)
            if current == 0 { return "" } // avant le départ, pas de compteur
            return CircuitL10n.format("Lap %lld", current) + (total.map { " / \($0)" } ?? "")
        }
        let row = sessionProgress.last { event in
            guard let date = CircuitSessionOption.parseDate(event.date), let cursor else { return false }
            return date <= cursor
        }
        guard let row, let remaining = row.remaining_seconds,
              let date = CircuitSessionOption.parseDate(row.date), let cursor else { return "Remaining —" }
        let value = Int(ceil(max(0, remaining - (row.extrapolating ? max(0, cursor.timeIntervalSince(date)) : 0))))
        let clock = value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
            : String(format: "%02d:%02d", value / 60, value % 60)
        return CircuitL10n.text(row.phase) + " · " + clock + (row.extrapolating ? "" : " · " + CircuitL10n.text("paused"))
    }

    var circuitSessionSelector: some View {
        TimelineView(.periodic(from: .now, by: 15)) { timeline in
            let live = selectedCircuitSession.map { isSessionLive($0, at: timeline.date) } ?? false
            AppHapticMenu(items: hapticSessionMenuItems(at: timeline.date),
                accessibilityTitle: CircuitL10n.text("Session")) {
                HStack(spacing: 7) {
                    ZStack {
                        Image(systemName: live ? "dot.radiowaves.left.and.right" : "flag.checkered")
                            .foregroundStyle(live ? Color.red : Color.white)
                            .opacity(isLoadingCircuitSessions ? 0 : 1)
                        CircuitLoadingIndicator(diameter: 20, label: "Loading sessions",
                            isLoading: isLoadingCircuitSessions)
                    }
                    Text(verbatim: gridPresentation.session.map { $0.session_name.lowercased() == "sprint" ? "Sprint Grid" : "Grid" }
                        ?? CircuitL10n.text(selectedCircuitSession?.title ?? "Overview"))
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold)).opacity(0.75)
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 13)
                .frame(height: 44)
                .modifier(CircuitControlGlass(shape: Capsule()))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isCircuitTransitioning)
        }
    }

    private func hapticSessionMenuItems(at now: Date) -> [AppHapticMenuItem] {
        let overview = AppHapticMenuItem(id: "overview", title: CircuitL10n.text("Overview"),
            selected: selectedCircuitSessionKey == nil && gridPresentation.session == nil) {
                selectCircuitSession(nil)
            }
        var sessions: [AppHapticMenuItem] = []
        if isLoadingCircuitSessions {
            sessions.append(AppHapticMenuItem(id: "loading", title: CircuitL10n.text("Loading sessions…"),
                enabled: false) {})
        } else if let message = circuitSessionsError {
            sessions.append(AppHapticMenuItem(id: "error", title: CircuitL10n.text(message), enabled: false) {})
            sessions.append(AppHapticMenuItem(id: "retry", title: CircuitL10n.text("Retry")) {
                circuitSessionsRetryGeneration += 1
            })
        } else if circuitSessions.isEmpty {
            sessions.append(AppHapticMenuItem(id: "empty", title: CircuitL10n.text("No sessions available"),
                enabled: false) {})
        } else {
            for session in circuitSessions {
                let live = isSessionLive(session, at: now)
                sessions.append(AppHapticMenuItem(id: "session-\(session.id)",
                    title: CircuitL10n.text(session.title),
                    symbol: live ? "circle.fill" : nil,
                    symbolTint: live ? .systemRed : nil,
                    symbolLabel: live ? CircuitL10n.text("LIVE") : nil,
                    selected: selectedCircuitSessionKey == session.id,
                    enabled: session.isAvailable(at: now)) {
                        guard session.isAvailable(at: Date()) else { return }
                        selectCircuitSession(session.id)
                    })
            }
        }
        return [overview, .section("sessions", sessions)]
    }

    func normalizedSessionEvent(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive],
            locale: Locale(identifier: "en_US_POSIX")).filter { $0.isLetter }
    }

    func fetchCircuitSessionOptions<T: Decodable & Sendable>(
        _ type: T.Type, endpoint: String, filters: [String: String],
        network: URLSession = .shared
    ) async throws -> T {
        let url = try CircuitLocalURL.make(base: CircuitLiveTimingConfig.baseURL, endpoint: endpoint,
            filters: filters.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) })
        let result = try await CircuitLocalHTTP.shared.decoded(type, url: url, network: network)
        try Task.checkCancellation()
        return result
    }

    @MainActor
    func loadCircuitSessions() async {
        let requestID = circuitSessionsRequestID
        if circuitSessionsLoadedRequestID == requestID,
           circuitSessionsLoadedGeneration == circuitSessionsRetryGeneration,
           circuitSessionsError == nil { return }
        var delay: Double = 10
        while !Task.isCancelled, isCircuitPageVisible, scenePhase != .background,
              requestID == circuitSessionsRequestID {
            await loadCircuitSessionsPass()
            guard !Task.isCancelled, requestID == circuitSessionsRequestID,
                  circuitSessionsError != nil else { return }
            #if DEBUG
            print("Circuit sessions: new catalogue attempt in \(Int(delay)) s")
            #endif
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            delay = min(delay * 2, CIRCUIT_METADATA_RETRY_MAX_SECONDS)
        }
    }

    @MainActor
    func loadCircuitSessionsPass() async {
        guard !Task.isCancelled, let circuit = selectedCircuit else { return }
        let changesCircuit = circuitSessionsLoadedRequestID != circuitSessionsRequestID
        if changesCircuit { cancelCircuitDataLoads() }
        else { catalogRequestScope?.cancel() }
        let scope = CircuitDataRequestScope()
        catalogRequestScope = scope
        defer {
            scope.cancel()
            if catalogRequestScope?.id == scope.id { catalogRequestScope = nil }
        }
        let requestedID = circuitSessionsRequestID
        let requestedYear = circuitBrowsingYear
        let requestedGeneration = circuitSessionsRetryGeneration
        if changesCircuit {
            selectedCircuitSessionKey = nil
            circuitSessions = []
            circuitSessionsLoadedRequestID = nil
            circuitSessionsLoadedGeneration = -1
        }
        circuitSessionsError = nil
        isLoadingCircuitSessions = true
        #if DEBUG
        CircuitNetworkDebug.netLog("sessions pass start \(requestedID) changes=\(changesCircuit)")
        #endif
        // Même annulée, la passe qui possède encore l'étendue doit rendre la main : sinon le menu reste sur « Loading sessions… » sans requête en cours.
        defer {
            #if DEBUG
            CircuitNetworkDebug.netLog("sessions pass end cancelled=\(Task.isCancelled) owner=\(catalogRequestScope?.id == scope.id) count=\(circuitSessions.count) error=\(circuitSessionsError ?? "nil")")
            #endif
            if circuitSessionsRequestID == requestedID, catalogRequestScope?.id == scope.id {
                isLoadingCircuitSessions = false
            }
        }
        do {
            let sessions = try await withTaskCancellationHandler {
                let annual = try await fetchCircuitSessionOptions(
                    [CircuitSessionOption].self, endpoint: "sessions",
                    filters: ["year": String(requestedYear)], network: scope.network)
                let resolution = CircuitPerformanceDiagnostics.shared.begin("SessionCatalogResolve")
                var identity = CircuitCalibrationLibrary.identity(for: circuit, year: requestedYear)
                let groups = Dictionary(grouping: annual, by: \.meeting_key)
                func groupMatch() -> [CircuitSessionOption]? {
                    CircuitIdentityResolver.uniqueMatch(identity, in: Array(groups.values)) { group in
                        CircuitIdentityDescriptor(
                            names: group.flatMap { [$0.location, $0.circuit_short_name].compactMap { $0 } },
                            circuitKey: group.first?.circuit_key, meetingKey: group.first?.meeting_key,
                            year: requestedYear)
                    }
                }
                var match = groupMatch()
                CircuitPerformanceDiagnostics.shared.end(resolution)
                // Le dessin FIA et l'API nomment parfois le circuit autrement (« Yas Island » en 2025, « Yas Marina » en 2026) :
                // la saison précédente donne la clé du circuit, qui ne change pas d'une année à l'autre.
                if match == nil, identity.circuitKey == nil,
                   let previous = try? await fetchCircuitSessionOptions([CircuitSessionOption].self, endpoint: "sessions",
                        filters: ["year": String(requestedYear - 1)], network: scope.network),
                   let old = CircuitIdentityResolver.uniqueMatch(identity,
                        in: Array(Dictionary(grouping: previous, by: \.meeting_key).values), identity: { group in
                            CircuitIdentityDescriptor(
                                names: group.flatMap { [$0.location, $0.circuit_short_name].compactMap { $0 } },
                                circuitKey: nil, year: requestedYear)
                        })?.first?.circuit_key {
                    identity.circuitKey = old
                    match = groupMatch()
                }
                if let match { return match }
                let meetings = try await fetchCircuitSessionOptions(
                    [CircuitMeetingOption].self, endpoint: "meetings",
                    filters: ["year": String(requestedYear)], network: scope.network)
                guard let meeting = CircuitIdentityResolver.uniqueMatch(identity, in: meetings,
                    identity: { meeting in
                        CircuitIdentityDescriptor(
                            names: [meeting.location, meeting.circuit_short_name].compactMap { $0 },
                            events: [meeting.meeting_name, meeting.meeting_official_name].compactMap { $0 },
                            circuitKey: meeting.circuit_key, meetingKey: meeting.meeting_key, year: requestedYear)
                    }) else {
                    throw CircuitLocationError.message("No unique match for \(circuit.metadata.circuit) in \(requestedYear).")
                }
                return annual.filter { $0.meeting_key == meeting.meeting_key }
            } onCancel: { scope.cancel() }
            try Task.checkCancellation()
            guard circuitSessionsRequestID == requestedID, catalogRequestScope?.id == scope.id else { return }
            circuitSessions = sessions.sorted {
                let a = $0.startDate ?? .distantFuture
                let b = $1.startDate ?? .distantFuture
                return a == b ? $0.session_key < $1.session_key : a < b
            }
            circuitSessionsLoadedRequestID = requestedID
            circuitSessionsLoadedGeneration = requestedGeneration
            if let selected = selectedCircuitSessionKey,
               !circuitSessions.contains(where: { $0.session_key == selected }) {
                selectedCircuitSessionKey = nil
            }
        } catch {
            guard !Task.isCancelled, circuitSessionsRequestID == requestedID,
                  catalogRequestScope?.id == scope.id else { return }
            circuitSessionsError = error.localizedDescription
            #if DEBUG
            print("⚠️ Circuit sessions: \(error)")
            #endif
        }
    }

    func circuitIdentifier(_ circuit: FIACircuit) -> String {
        "\(circuit.metadata.year)|\(circuit.metadata.event)|\(circuit.metadata.circuit)"
    }

    private var preparedCircuitMenuEntries: [CircuitMenuEntry] {
        let span = CircuitPerformanceDiagnostics.shared.begin("CircuitMenuPrepare")
        defer { CircuitPerformanceDiagnostics.shared.end(span) }
        func nameKey(_ name: String) -> String {
            name.folding(options: .caseInsensitive, locale: nil)
        }
        var counts: [String: Int] = [:]
        for circuit in availableCircuits {
            counts[nameKey(circuit.metadata.circuit), default: 0] += 1
        }
        return chronologicalCircuits.map { circuit in
            let name = circuit.metadata.circuit
            let title = (counts[nameKey(name)] ?? 0) > 1
                ? "\(name) · \(circuit.metadata.year)" : name
            return CircuitMenuEntry(id: circuitIdentifier(circuit), title: title, compactTitle: name)
        }
    }

    // MARK: - Filtres

    var filterMenu: some View {
        // Même menu natif haptique que les listes année / circuit / session.
        AppHapticMenu(items: CircuitOverlayFilter.allCases.map { filter in
            AppHapticMenuItem(id: filter.rawValue, title: CircuitL10n.text(filter.title), symbol: filter.icon,
                selected: activeFilters.contains(filter), keepsPresented: true) { toggleFilter(filter) }
        }, accessibilityTitle: CircuitL10n.text("Layers")) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .modifier(CircuitControlGlass(shape: Circle()))
                if !activeFilters.isEmpty {
                    Text(verbatim: CircuitL10n.text("\(activeFilters.count)"))
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(minWidth: 17, minHeight: 17)
                        .background(Color.red, in: Circle())
                        .offset(x: 4, y: -2)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isCircuitTransitioning)
    }

    var filterPopoverContent: some View {
        // Toutes les lignes visibles d'emblée (aucun défilement) ; la taille suit le contenu.
        VStack(spacing: 0) {
            ForEach(Array(CircuitOverlayFilter.allCases.enumerated()), id: \.element) { index, filter in
                if index > 0 { filterRowDivider }
                filterPopoverRow(filter)
            }
        }
        .padding(.vertical, 4)
        .frame(width: 240)
    }

    @ViewBuilder
    func filterPopoverRow(_ filter: CircuitOverlayFilter) -> some View {
        Button {
            AppHaptics.shared.play(.menuSelection)
            toggleFilter(filter)
        } label: {
            HStack(spacing: 11) {
                Image(systemName: filter.icon)
                    .font(.system(size: 15, weight: .medium)).frame(width: 22)
                    .foregroundStyle(activeFilters.contains(filter) ? Color.accentColor : Color.secondary)
                Text(verbatim: CircuitL10n.text(filter.title))
                    .font(.system(size: 15, weight: .regular)).lineLimit(1)
                Spacer(minLength: 8)
                if activeFilters.contains(filter) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.blue)
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var filterRowDivider: some View { Divider().padding(.leading, 48) }

    func toggleFilter(_ filter: CircuitOverlayFilter) {
        if activeFilters.contains(filter) { activeFilters.remove(filter) }
        else { activeFilters.insert(filter) }
    }
}
