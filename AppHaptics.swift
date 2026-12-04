import SwiftUI
import UIKit
import CoreHaptics

/// Shared by the main view and the separate Duo toolbar hosting window.
@MainActor
final class AppHaptics {
    static let shared = AppHaptics()
    nonisolated enum Kind: Hashable, Sendable { case tap, selection, minute, boundary, snap, menuOpen, menuSelection }
    var isEnabled = true
    private var engine: CHHapticEngine?
    private var players: [Kind: any CHHapticPatternPlayer] = [:]
    private var lastEvent: TimeInterval = -100
    private var retryAfter: TimeInterval = 0
    private var lastByKind: [Kind: TimeInterval] = [:]
    private let selection = UISelectionFeedbackGenerator()
    private let impact = UIImpactFeedbackGenerator(style: .soft)

    private init() {}

    func prepare() {
        guard isEnabled, UIApplication.shared.applicationState == .active else { return }
        guard ProcessInfo.processInfo.systemUptime >= retryAfter else { return }
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            if engine == nil {
                let newEngine = try CHHapticEngine()
                newEngine.playsHapticsOnly = true
                newEngine.isAutoShutdownEnabled = true
                newEngine.resetHandler = { [weak self] in
                    Task { @MainActor in self?.players.removeAll() }
                }
                // start() is called before each event, including after idle
                // shutdown or an interruption; players are rebuilt on reset.
                engine = newEngine
            }
            try engine?.start()
        } catch {
            players.removeAll(); engine = nil
            retryAfter = ProcessInfo.processInfo.systemUptime + 2
        }
    }

    func play(_ kind: Kind = .tap) {
        guard isEnabled, UIApplication.shared.applicationState == .active else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let interval: Double = kind == .boundary ? 0.18 : (kind == .selection ? 0.065 : 0.045)
        let globalGap: Double = kind == .tap || kind == .selection ? 0.025 : 0
        guard now - lastEvent >= globalGap, now - (lastByKind[kind] ?? -100) >= interval else { return }
        lastEvent = now; lastByKind[kind] = now
        prepare()
        if let engine {
            do {
                let player: any CHHapticPatternPlayer
                if let existing = players[kind] { player = existing }
                else {
                    player = try engine.makePlayer(with: pattern(kind))
                    players[kind] = player
                }
                try player.start(atTime: CHHapticTimeImmediate)
                return
            } catch {
                players.removeAll(); self.engine = nil
                retryAfter = now + 2
            }
        }
        // Best-effort fallback when Core Haptics is unavailable/interrupted.
        if kind == .selection { selection.selectionChanged() }
        else { impact.impactOccurred(intensity: kind == .boundary ? 0.65 : 0.4) }
    }

    private func pattern(_ kind: Kind) throws -> CHHapticPattern {
        func pulse(_ intensity: Float, _ sharpness: Float, at time: Double = 0) -> CHHapticEvent {
            CHHapticEvent(eventType: .hapticTransient, parameters: [
                .init(parameterID: .hapticIntensity, value: intensity),
                .init(parameterID: .hapticSharpness, value: sharpness)
            ], relativeTime: time)
        }
        let events: [CHHapticEvent]
        switch kind {
        case .menuOpen: events = [pulse(0.4, 0.4)]
        case .menuSelection: events = [pulse(0.38, 0.65)]
        case .tap: events = [pulse(0.32, 0.35)]
        case .selection: events = [pulse(0.16, 0.55)]
        case .minute: events = [pulse(0.38, 0.65)]
        case .snap: events = [pulse(0.48, 0.75)]
        case .boundary: events = [pulse(0.5, 0.18), pulse(0.18, 0.1, at: 0.045)]
        }
        return try CHHapticPattern(events: events, parameters: [])
    }
}

extension Binding where Value: Equatable {
    /// The setter is invoked by the Picker/Toggle, never by playback refreshes.
    @MainActor func appHapticSelection() -> Binding<Value> {
        Binding(get: { wrappedValue }, set: { value in
            AppHaptics.shared.play(.menuSelection)
            guard value != wrappedValue else { return }
            wrappedValue = value
        })
    }
}

private struct AppScrollHaptics: ViewModifier {
    let axis: Axis
    @State private var touching = false
    @State private var lastStep: Int?
    @State private var lastEdge = 0

    nonisolated private static func metrics(_ geometry: ScrollGeometry, axis: Axis) -> (offset: Double, limit: Double) {
        let vertical = axis == .vertical
        let leading = vertical ? geometry.contentInsets.top : geometry.contentInsets.leading
        let trailing = vertical ? geometry.contentInsets.bottom : geometry.contentInsets.trailing
        let offset = vertical ? geometry.contentOffset.y : geometry.contentOffset.x
        let content = vertical ? geometry.contentSize.height : geometry.contentSize.width
        let viewport = vertical ? geometry.containerSize.height : geometry.containerSize.width
        return (Double(offset + leading), Double(max(0, content - viewport + leading + trailing)))
    }

    func body(content: Content) -> some View {
        let axis = self.axis
        return content
            .onScrollPhaseChange { _, phase, context in
                touching = phase == .interacting
                if touching {
                    lastStep = Int(floor(Self.metrics(context.geometry, axis: axis).offset / 44))
                    lastEdge = 0
                    AppHaptics.shared.prepare()
                }
            }
            .onScrollGeometryChange(for: AppScrollHapticPosition.self) { geometry in
                let value = Self.metrics(geometry, axis: axis)
                return AppScrollHapticPosition(offset: value.offset, limit: value.limit)
            } action: { _, position in
                guard touching, position.limit > 1 else { return }
                let edge = position.offset < -3 ? -1 : (position.offset > position.limit + 3 ? 1 : 0)
                if edge != 0 {
                    if edge != lastEdge { AppHaptics.shared.play(.boundary) }
                } else {
                    let step = Int(floor(position.offset / 44))
                    if let lastStep, step != lastStep { AppHaptics.shared.play(.selection) }
                    lastStep = step
                }
                lastEdge = edge
            }
            .onDisappear { touching = false }
    }
}

nonisolated private struct AppScrollHapticPosition: Equatable, Sendable {
    let offset: Double
    let limit: Double
}

extension View {
    func appScrollHaptics(axis: Axis = .vertical) -> some View {
        modifier(AppScrollHaptics(axis: axis))
    }

    /// For a single existing control whose action lives in another source file.
    /// Simultaneous recognition preserves the control's own tap handling.
    func appHapticTap() -> some View {
        modifier(AppControlTapHaptics())
    }
}

private struct AppControlTapHaptics: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    func body(content: Content) -> some View {
        content.simultaneousGesture(TapGesture().onEnded {
            if isEnabled { AppHaptics.shared.play(.tap) }
        })
    }
}

extension Binding where Value == Double {
    /// Light steps for opacity sliders; the displayed value stays continuous.
    @MainActor func appHapticSteps(step: Double = 0.05) -> Binding<Double> {
        Binding(get: { wrappedValue }, set: { value in
            guard value.isFinite, step > 0 else { return }
            let old = wrappedValue
            if value != old {
                if value == 0 || value == 1 { AppHaptics.shared.play(.snap) }
                else if Int(floor(value / step)) != Int(floor(old / step)) {
                    AppHaptics.shared.play(.selection)
                }
                wrappedValue = value
            }
        })
    }
}

/// A menu row has a stable ID; actions always resolve against the latest state,
/// even when the Duo hosting view refreshes while the native menu is open.
@MainActor
struct AppHapticMenuItem {
    let id: String
    let title: String
    let symbol: String?
    /// Couleur du symbole (sinon celle du texte) et description lue à la place de la couleur.
    var symbolTint: UIColor? = nil
    var symbolLabel: String? = nil
    let selected: Bool
    let enabled: Bool
    let children: [AppHapticMenuItem]?
    let action: (() -> Void)?
    /// Le menu reste ouvert après le choix (fermé par un appui à l'extérieur ou après 5 s d'inactivité).
    let keepsPresented: Bool

    init(id: String, title: String, symbol: String? = nil, symbolTint: UIColor? = nil,
         symbolLabel: String? = nil, selected: Bool = false,
         enabled: Bool = true, keepsPresented: Bool = false, action: @escaping () -> Void) {
        self.id = id; self.title = title; self.symbol = symbol
        self.symbolTint = symbolTint; self.symbolLabel = symbolLabel
        self.selected = selected; self.enabled = enabled; self.keepsPresented = keepsPresented
        children = nil; self.action = action
    }
    private init(section id: String, children: [AppHapticMenuItem]) {
        self.id = id; title = ""; symbol = nil; selected = false; enabled = true; keepsPresented = false
        self.children = children; action = nil
    }
    static func section(_ id: String, _ children: [AppHapticMenuItem]) -> Self {
        Self(section: id, children: children)
    }
}

struct AppHapticMenu<Label: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(AppMenuInteractionCoordinator.self) private var interactions
    let items: [AppHapticMenuItem]
    let accessibilityTitle: String
    private let label: Label

    init(items: [AppHapticMenuItem], accessibilityTitle: String,
         @ViewBuilder label: () -> Label) {
        self.items = items; self.accessibilityTitle = accessibilityTitle
        self.label = label()
    }
    @State private var isOpen = false
    var body: some View {
        // Le bouton source disparaît pendant que le menu est ouvert (le menu natif s'y déploie).
        label.accessibilityHidden(true)
            .opacity(isOpen ? 0 : 1)
            .overlay {
                AppHapticMenuControl(items: items, title: accessibilityTitle,
                    enabled: isEnabled, interactions: interactions, onOpenChange: { isOpen = $0 })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
    }
}

private struct AppHapticMenuControl: UIViewRepresentable {
    let items: [AppHapticMenuItem]
    let title: String
    let enabled: Bool
    let interactions: AppMenuInteractionCoordinator
    let onOpenChange: (Bool) -> Void
    func makeUIView(context: Context) -> AppHapticMenuButton {
        let button = AppHapticMenuButton(type: .custom)
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = .fixed
        button.backgroundColor = .clear
        button.isAccessibilityElement = true
        return button
    }
    func updateUIView(_ button: AppHapticMenuButton, context: Context) {
        button.onOpenChange = onOpenChange
        button.configure(items: items, title: title, enabled: enabled, interactions: interactions)
    }
    static func dismantleUIView(_ button: AppHapticMenuButton, coordinator: Void) {
        button.finishInteraction()
    }
}

@MainActor
private final class AppHapticMenuButton: UIButton, AppMenuDefersCollapse {
    private var items: [AppHapticMenuItem] = []
    private var signature: [String] = []
    private var menuActive = false
    private var menuInteractions: AppMenuInteractionCoordinator?
    private var token: UUID?
    private var idleTask: Task<Void, Never>?
    var onOpenChange: ((Bool) -> Void)?

    func configure(items: [AppHapticMenuItem], title: String, enabled: Bool,
                   interactions: AppMenuInteractionCoordinator) {
        self.items = items
        self.menuInteractions = interactions
        accessibilityLabel = title
        isEnabled = enabled
        refreshIfClosed()
    }
    private func fingerprint(_ rows: [AppHapticMenuItem]) -> [String] {
        rows.flatMap { row in
            [row.id, row.title, row.symbol ?? "", String(row.selected), String(row.enabled),
             row.children == nil ? "action" : "section"] + fingerprint(row.children ?? [])
        }
    }
    private func refreshIfClosed() {
        guard !menuActive else { return }
        let next = fingerprint(items)
        guard menu == nil || next != signature else { return }
        signature = next
        menu = UIMenu(children: elements(items))
    }
    private func elements(_ rows: [AppHapticMenuItem]) -> [UIMenuElement] {
        rows.map { row -> UIMenuElement in
            if let children = row.children {
                return UIMenu(options: .displayInline, children: elements(children))
            }
            let id = row.id
            var image = row.symbol.flatMap { UIImage(systemName: $0) }
            if let tint = row.symbolTint { image = image?.withTintColor(tint, renderingMode: .alwaysOriginal) }
            image?.accessibilityLabel = row.symbolLabel
            return UIAction(title: row.title, image: image,
                attributes: {
                    var a: UIMenuElement.Attributes = []
                    if !row.enabled { a.insert(.disabled) }
                    if row.keepsPresented { a.insert(.keepsMenuPresented) }
                    return a
                }(),
                state: row.selected ? .on : .off) { [weak self] _ in
                self?.choose(id)
            }
        }
    }
    private func find(_ id: String, in rows: [AppHapticMenuItem]) -> AppHapticMenuItem? {
        for row in rows {
            if row.id == id, row.children == nil { return row }
            if let children = row.children, let match = find(id, in: children) { return match }
        }
        return nil
    }
    private func choose(_ id: String) {
        guard let item = find(id, in: items), item.enabled else { return }
        // The row action fires even when it is already selected.
        AppHaptics.shared.play(.menuSelection)
        item.action?()
        guard item.keepsPresented else { return }
        // Menu resté ouvert : rafraîchit les coches une fois l'état SwiftUI propagé, et relance les 5 s d'inactivité.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, self.menuActive else { return }
            self.contextMenuInteraction?.updateVisibleMenu { _ in UIMenu(children: self.elements(self.items)) }
        }
        restartIdleDismiss()
    }
    private func restartIdleDismiss() {
        idleTask?.cancel()
        idleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, self.menuActive else { return }
            self.contextMenuInteraction?.dismissMenu()
        }
    }
    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
        willDisplayMenuFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?) {
        menuActive = true
        onOpenChange?(true)
        if token == nil { token = menuInteractions?.beginInteraction() }
        AppHaptics.shared.play(.menuOpen)
        if items.contains(where: { $0.keepsPresented }) { restartIdleDismiss() }
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
    }
    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
        willEndFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?) {
        // Le bouton source revient dès le début de la fermeture (et non après son animation) : sinon il reste
        // invisible pendant que le menu se replie, puis réapparaît d'un coup.
        onOpenChange?(false)
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        if let animator { animator.addCompletion { [weak self] in self?.finishInteraction() } }
        else { finishInteraction() }
    }
    func finishInteraction() {
        menuActive = false
        onOpenChange?(false)
        idleTask?.cancel(); idleTask = nil
        if let token { menuInteractions?.endInteraction(token); self.token = nil }
        refreshIfClosed()
    }
}
