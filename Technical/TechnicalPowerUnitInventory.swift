import SwiftUI
import Combine
import simd

// Shared by the car renderer and the inventory layout, in screen points.
nonisolated enum TechnicalPUInventoryLayout {
    static let bottomPadding: CGFloat = 24
    static func carWidthFraction(isDuo: Bool) -> CGFloat { isDuo ? 1.0 / 3.0 : 0.90 }
    static func carHeight(size: CGSize, isDuo: Bool) -> CGFloat {
        isDuo ? size.width * carWidthFraction(isDuo: true) * 0.20
              : min(160.0, size.height * 0.25)
    }
}

nonisolated enum TechnicalPUInventoryCategory: String, CaseIterable, Identifiable {
    case ice = "ICE", turbo = "TC", exhaust = "EXH", mguK = "MGU-K", battery = "ES", electronics = "PU-CE", ancillary = "PU-ANC"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ice: return "ICE"
        case .turbo: return TechnicalL10n.string("Turbo")
        case .exhaust: return TechnicalL10n.string("Exhaust")
        case .mguK: return "MGU-K"
        case .battery: return TechnicalL10n.string("Battery")
        case .electronics: return "PU-CE"
        case .ancillary: return "PU-ANC"
        }
    }
    var fullName: String {
        switch self {
        case .ice: return TechnicalL10n.string("Internal combustion engine")
        case .turbo: return TechnicalL10n.string("Turbocharger")
        case .exhaust: return TechnicalL10n.string("Exhaust system")
        case .mguK: return TechnicalL10n.string("Motor Generator Unit – Kinetic")
        case .battery: return TechnicalL10n.string("Energy store (battery)")
        case .electronics: return TechnicalL10n.string("Power unit control electronics")
        case .ancillary: return TechnicalL10n.string("Power unit ancillary components")
        }
    }
    static func from(_ value: String) -> Self? {
        let key = normalized(value)
        return allCases.first { normalized($0.rawValue) == key }
    }
    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber }
    }
    static func forPart(_ name: String) -> Self? {
        if name == "18_RearStructure__TailExhaustRegion" { return .exhaust }
        guard name.hasPrefix("PU__") else { return nil }
        let key = name.lowercased()
        if key.contains("cable") || key.contains("hose_adapter") || key.contains("cooling_system") || key.contains("connectors") { return .ancillary }
        if key.contains("electronics") || key.contains("invertor") { return .electronics }
        if key.contains("battery") { return .battery }
        if key.contains("motor") { return .mguK }
        if key.contains("exhaust") { return .exhaust }
        if key.contains("turbo") { return .turbo }
        return .ice
    }
}

nonisolated struct TechnicalPUInventoryDriver: Identifiable {
    let id: String
    let name: String
    let number: String
    let team: String
    let counts: [TechnicalPUInventoryCategory: Int]
    var firstUseDates: [TechnicalPUInventoryCategory: [Int: Date]] = [:]
}
nonisolated struct TechnicalPUInventorySlot: Identifiable {
    let category: TechnicalPUInventoryCategory
    let number: Int
    let limit: Int
    let usedCount: Int
    // Nil means the server cannot infer this element's first installation date.
    var firstUseDate: Date? = nil
    var id: String { category.rawValue + "-" + String(number) }
    var used: Bool { number <= usedCount }
    var excess: Bool { number > limit }
    static let unusedOpacity: Float = 0.05
    var targetOpacity: Float { used ? 1 : Self.unusedOpacity }
    var targetColor: SIMD3<Float>? {
        if excess { return SIMD3(0.95, 0.10, 0.13) }
        if number == 1 { return nil } // Keep team colour for PU #1, at the bottom.
        return SIMD3(0.57, 0.61, 0.67)
    }
}

// Presentation values are independent of the selected driver's target counters.
// They can retain outgoing units and survive an interrupted transition.
nonisolated struct TechnicalPUInventoryVisual {
    var slot: TechnicalPUInventorySlot
    var opacity: Float
    var unitScale: Float
    var tint: SIMD3<Float>
    var teamColorWeight: Float
    var metallic: Float

    static func target(_ slot: TechnicalPUInventorySlot) -> Self {
        Self(slot: slot, opacity: slot.targetOpacity, unitScale: 1,
             tint: slot.targetColor ?? .zero, teamColorWeight: slot.targetColor == nil ? 1 : 0,
             metallic: slot.number == 1 ? 0.15 : (slot.excess ? 0.3 : 0.65))
    }
    func interpolated(to target: Self, amount: Float) -> Self {
        // An already visible reserve gets a gentle zoom when it becomes used;
        // completely new units grow from zero via their start/end scales.
        let activation: Float = target.slot.used && !slot.used && unitScale > 0.9 ? 0.10 : 0
        let activationZoom = 1 + activation * sin(Float.pi * amount)
        return Self(slot: target.slot,
             opacity: opacity + (target.opacity-opacity)*amount,
             unitScale: (unitScale + (target.unitScale-unitScale)*amount) * activationZoom,
             tint: tint + (target.tint-tint)*amount,
             teamColorWeight: teamColorWeight + (target.teamColorWeight-teamColorWeight)*amount,
             metallic: metallic + (target.metallic-metallic)*amount)
    }
}

// Reads the existing JSON independently of its Swift model's private API.
// Supports keyed counters and per-element arrays; rejects missing counters.
nonisolated enum TechnicalPUInventoryData {
    nonisolated struct Snapshot { let drivers: [TechnicalPUInventoryDriver]; let limits: [TechnicalPUInventoryCategory: Int] }
    nonisolated enum Failure: LocalizedError {
        case unsupported
        var errorDescription: String? { TechnicalL10n.string("No recognised driver counters in the PU file.") }
    }
    static func parse(data: Data) throws -> Snapshot {
        let document = try TechnicalPUServerDocument.decode(data)
        let limits = Dictionary(uniqueKeysWithValues: document.limits.compactMap { code, value in
            TechnicalPUInventoryCategory.from(code).map { ($0, value) }
        })
        let drivers = document.drivers.map { driver in
            let counts = Dictionary(uniqueKeysWithValues: driver.counts.compactMap { code, value in
                TechnicalPUInventoryCategory.from(code).map { ($0, value) }
            })
            var dates: [TechnicalPUInventoryCategory: [Int: Date]] = [:]
            for (code, element) in driver.elements {
                guard let category = TechnicalPUInventoryCategory.from(code) else { continue }
                dates[category] = Dictionary(uniqueKeysWithValues: element.units.compactMap { unit in
                    guard let text = unit.firstUseDate, let date = TechnicalPUServerDocument.calendarDate(text) else { return nil }
                    return (unit.number, date)
                })
            }
            return TechnicalPUInventoryDriver(id: driver.id, name: driver.name, number: driver.number,
                                               team: driver.team, counts: counts, firstUseDates: dates)
        }
        return Snapshot(drivers: drivers, limits: limits)
    }
}

@MainActor final class TechnicalPUInventoryState: ObservableObject {
    @Published var usesDuoLayout = false {
        didSet { if oldValue != usesDuoLayout { renderRequested?() } }
    }
    @Published private(set) var progress: Float = 0
    @Published var driverID: String = "" {
        didSet {
            selectedSlotID = nil
            if driverID != oldValue { retargetInventory() }
            renderRequested?()
        }
    }
    @Published var selectedSlotID: String? = nil
    private(set) var rotationTime: TimeInterval = 0
    @Published private(set) var drivers: [TechnicalPUInventoryDriver] = []
    @Published private(set) var error: String?
    @Published private(set) var isLoading = false
    @Published private(set) var events: [TechnicalPUTimelineEvent] = []
    @Published var selectedEventID: String? = nil {
        didSet {
            if selectedEventID != oldValue {
                selectedSlotID = nil
                loadingToken = UUID(); isLoading = false
            }
        }
    }
    @Published private(set) var loadedEventID: String? = nil
    @Published private(set) var isCalendarLoading = false
    @Published private(set) var calendarError: String?
    private var calendarKey: String?
    private var calendarToken: UUID?
    private var loadingToken: UUID?
    private var loadedKey: String?
    private var lastSuccess: Date?
    private var selectedTeam: (id: String, name: String)?
    private(set) var limits: [TechnicalPUInventoryCategory: Int] = [:]
    private(set) var teamDrivers: [TechnicalPUInventoryDriver] = []
    private(set) var slotRects: [String: CGRect] = [:]
    private(set) var viewport: CGRect = .zero
    var renderRequested: (() -> Void)?
    private var transition: Task<Void, Never>?
    private var presented = false
    var isVisible: Bool { presented || progress > 0 }
    var driver: TechnicalPUInventoryDriver? { teamDrivers.first { $0.id == driverID } ?? teamDrivers.first }
    var slots: [TechnicalPUInventorySlot] {
        guard let driver else { return [] }
        return TechnicalPUInventoryCategory.allCases.flatMap { category -> [TechnicalPUInventorySlot] in
            guard let count = driver.counts[category], let limit = limits[category], limit > 0 else { return [] }
            return (1...max(limit, count)).map {
                TechnicalPUInventorySlot(category: category, number: $0, limit: limit, usedCount: count,
                                         firstUseDate: driver.firstUseDates[category]?[$0])
            }
        }
    }
    var rowCount: Int { max(1, slots.map(\.number).max() ?? 6) }
    var hasExcess: Bool { slots.contains { $0.excess && $0.used } }
    func loadEvents(base: String, year: Int, preferred: String?) async {
        let key = "\(base)|\(year)"
        let token = UUID()
        calendarToken = token; isCalendarLoading = true
        defer { if calendarToken == token { isCalendarLoading = false } }
        if calendarKey != key {
            loadingToken = UUID(); isLoading = false
            calendarKey = key; events = []; selectedEventID = nil; loadedEventID = nil
            loadedKey = nil; lastSuccess = nil; drivers = []; teamDrivers = []; driverID = ""
            error = nil; calendarError = nil
            retargetInventory()
            if let cached = await TechnicalPUServer.shared.cachedEvents(base: base, year: year),
               !Task.isCancelled, calendarToken == token {
                applyEvents(cached, year: year, preferred: preferred)
            }
        }
        do {
            let events = try await TechnicalPUServer.shared.events(base: base, year: year)
            try Task.checkCancellation()
            guard calendarToken == token else { return }
            applyEvents(events, year: year, preferred: preferred)
            calendarError = nil
        } catch {
            guard !Task.isCancelled, calendarToken == token else { return }
            calendarError = error.localizedDescription
            print("Technical PU calendar: \(error.localizedDescription)")
        }
    }
    private func applyEvents(_ values: [TechnicalPUTimelineEvent], year: Int, preferred: String?) {
        events = values
        if values.isEmpty {
            selectedEventID = nil; loadedEventID = nil; loadedKey = nil; lastSuccess = nil
            drivers = []; teamDrivers = []; driverID = ""; retargetInventory()
            return
        }
        if let selectedEventID, values.contains(where: { $0.id == selectedEventID }) { return }
        let saved = UserDefaults.standard.string(forKey: "technicalPUEvent.\(year)")
        if let saved, values.contains(where: { $0.id == saved }) { selectedEventID = saved }
        else {
            selectedEventID = TechnicalPUServer.initialEvent(in: values,
                preferred: preferred, year: year)
        }
    }
    func load(base: String, year: Int, eventID: String) async {
        if let event = events.first(where: { $0.id == eventID }), !event.canShowPowerUnits {
            drivers = []; teamDrivers = []; driverID = ""; loadedEventID = nil
            loadedKey = nil; lastSuccess = nil; retargetInventory()
            error = TechnicalL10n.string("No PU report published for this GP.")
            return
        }
        let override = eventID
        let key = "\(base)|\(year)|\(eventID)"
        if loadedKey == key, let lastSuccess, !drivers.isEmpty,
           Date().timeIntervalSince(lastSuccess) < TechnicalPUServerConfig.refreshInterval { return }
        let token = UUID()
        loadingToken = token; isLoading = true
        defer { if loadingToken == token { isLoading = false } }
        error = nil
        if loadedKey != key {
            // Keep the current car/units visible until the next validated GP is
            // ready, then let the existing morph interpolate to its counters.
            if let cached = await TechnicalPUServer.shared.cached(base: base, year: year, eventID: eventID, override: override),
               !Task.isCancelled, loadingToken == token, selectedEventID == eventID {
                do {
                    _ = try TechnicalPUServerDocument.decode(cached, year: year, circuit: eventID)
                    try applyServerData(cached)
                    loadedKey = key; loadedEventID = eventID; lastSuccess = nil
                    UserDefaults.standard.set(eventID, forKey: "technicalPUEvent.\(year)")
                } catch { print("Technical PU cached data: \(error.localizedDescription)") }
            }
        }
        do {
            let data = try await TechnicalPUServer.shared.fetch(base: base, year: year, eventID: eventID, override: override)
            try Task.checkCancellation()
            guard loadingToken == token, selectedEventID == eventID else { return }
            try applyServerData(data)
            loadedKey = key; loadedEventID = eventID
            UserDefaults.standard.set(eventID, forKey: "technicalPUEvent.\(year)")
            lastSuccess = Date(); error = nil
        } catch {
            guard loadingToken == token, !Task.isCancelled, selectedEventID == eventID else { return }
            self.error = drivers.isEmpty ? error.localizedDescription
                : TechnicalL10n.string("Keeping the last valid PU data. ") + error.localizedDescription
            print("Technical PU: \(self.error ?? "")")
            if let loadedEventID, selectedEventID == eventID, loadedEventID != eventID {
                // A failed switch must not label old counters as the requested GP.
                drivers = []; teamDrivers = []; driverID = ""
                self.loadedEventID = nil; loadedKey = nil; lastSuccess = nil
                retargetInventory()
            }
        }
    }
    private func applyServerData(_ bytes: Data) throws {
        let snapshot = try TechnicalPUInventoryData.parse(data: bytes)
        let previousID = driverID
        drivers = snapshot.drivers; limits = snapshot.limits
        if let selectedTeam { selectTeam(id: selectedTeam.id, name: selectedTeam.name) }
        // Same driver, updated counters/dates: use the existing smooth transition.
        if previousID == driverID { retargetInventory() }
        renderRequested?()
    }
    func selectTeam(id: String, name: String) {
        selectedTeam = (id, name)
        let keys = [id, name].map(TechnicalPUInventoryCategory.normalized)
        teamDrivers = drivers.filter { driver in
            let value = TechnicalPUInventoryCategory.normalized(driver.team)
            return keys.contains { key in value == key || (key.count > 3 && value.contains(key)) }
        }
        if !teamDrivers.contains(where: { $0.id == driverID }) { driverID = teamDrivers.first?.id ?? "" }
        renderRequested?()
    }
    private struct InventoryMorph {
        let id: UUID
        let targetSlots: [TechnicalPUInventorySlot]
        let starts: [String: TechnicalPUInventoryVisual]
        let ends: [String: TechnicalPUInventoryVisual]
        var startRects: [String: CGRect]
        var endRects: [String: CGRect]
        var elapsed: TimeInterval = 0
        var waitingForLayout: Bool
    }
    @Published private(set) var isMorphing = false
    private(set) var renderSlots: [TechnicalPUInventorySlot] = []
    private var visualValues: [String: TechnicalPUInventoryVisual] = [:]
    private var renderRects: [String: CGRect] = [:]
    private var inventoryMorph: InventoryMorph?
    private var inventoryMorphTask: Task<Void, Never>?
    private let inventoryMorphDuration: TimeInterval = 0.60

    func visual(for slot: TechnicalPUInventorySlot) -> TechnicalPUInventoryVisual {
        visualValues[slot.id] ?? .target(slot)
    }
    func renderedRect(for id: String) -> CGRect? { renderRects[id] ?? slotRects[id] }

    private func retargetInventory() {
        let targets = slots
        inventoryMorphTask?.cancel()
        if !isVisible || visualValues.isEmpty {
            inventoryMorph = nil; isMorphing = false
            renderSlots = targets
            visualValues = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, TechnicalPUInventoryVisual.target($0)) })
            renderRects = slotRects
            renderRequested?()
            return
        }
        // Freeze the currently displayed values, including an unfinished morph.
        var starts = visualValues
        var ends = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, TechnicalPUInventoryVisual.target($0)) })
        for slot in targets where starts[slot.id] == nil {
            var incoming = TechnicalPUInventoryVisual.target(slot)
            incoming.opacity = 0; incoming.unitScale = 0
            starts[slot.id] = incoming
        }
        for (id, current) in starts where ends[id] == nil {
            var outgoing = current
            outgoing.opacity = 0; outgoing.unitScale = 0
            ends[id] = outgoing
        }
        var union = targets
        let targetIDs = Set(targets.map(\.id))
        union.append(contentsOf: renderSlots.filter { !targetIDs.contains($0.id) })
        renderSlots = union; visualValues = starts
        let layoutIDs = Set(slotRects.keys.filter { !$0.hasPrefix("__") })
        let waiting = layoutIDs != targetIDs
        inventoryMorph = InventoryMorph(id: UUID(), targetSlots: targets, starts: starts, ends: ends,
            startRects: renderRects, endRects: slotRects, waitingForLayout: waiting)
        isMorphing = true
        if !waiting { startInventoryMorph() }
        renderRequested?()
    }

    private func startInventoryMorph() {
        guard var morph = inventoryMorph else { return }
        morph.waitingForLayout = false
        for slot in renderSlots {
            // A new unit grows at its final row's centre instead of flying in
            // from a missing/zero-sized layout rectangle.
            if morph.startRects[slot.id] == nil, let end = morph.endRects[slot.id] {
                morph.startRects[slot.id] = end
                renderRects[slot.id] = end
            }
        }
        inventoryMorph = morph
        let ticket = morph.id
        inventoryMorphTask = Task { @MainActor [weak self] in
            var lastTick = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled, let self {
                guard var current = self.inventoryMorph, current.id == ticket else { return }
                let now = ProcessInfo.processInfo.systemUptime
                current.elapsed += min(0.1, max(0, now-lastTick)); lastTick = now
                self.inventoryMorph = current
                let t = Float(min(1, current.elapsed / self.inventoryMorphDuration))
                let eased = min(1, max(0, t*t*(3-2*t)))
                self.applyInventoryMorph(current, amount: eased)
                if t >= 1 {
                    self.renderSlots = current.targetSlots
                    self.visualValues = Dictionary(uniqueKeysWithValues: current.targetSlots.map { ($0.id, TechnicalPUInventoryVisual.target($0)) })
                    self.renderRects = current.endRects
                    self.inventoryMorph = nil; self.isMorphing = false
                    self.renderRequested?()
                    return
                }
                self.renderRequested?()
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func applyInventoryMorph(_ morph: InventoryMorph, amount: Float) {
        let fraction = CGFloat(amount)
        for (id, start) in morph.starts {
            guard let end = morph.ends[id] else { continue }
            visualValues[id] = start.interpolated(to: end, amount: amount)
            guard let a = morph.startRects[id] ?? morph.endRects[id] else { continue }
            let b = morph.endRects[id] ?? a
            renderRects[id] = CGRect(x: a.minX+(b.minX-a.minX)*fraction,
                                     y: a.minY+(b.minY-a.minY)*fraction,
                                     width: a.width+(b.width-a.width)*fraction,
                                     height: a.height+(b.height-a.height)*fraction)
        }
    }

    private func updateInventoryLayout(_ rects: [String: CGRect], previous: [String: CGRect]) {
        guard var morph = inventoryMorph else { renderRects = rects; return }
        let layoutIDs = Set(rects.keys.filter { !$0.hasPrefix("__") })
        let targetIDs = Set(morph.targetSlots.map(\.id))
        guard layoutIDs == targetIDs else { return }
        if morph.waitingForLayout {
            morph.endRects = rects; inventoryMorph = morph
            startInventoryMorph()
            return
        }
        // Scrolling translates both endpoints together; the morph keeps following
        // the visible columns rather than pulling them back towards old coordinates.
        for category in TechnicalPUInventoryCategory.allCases {
            let firstID = category.rawValue + "-1"
            guard let old = previous[firstID], let new = rects[firstID],
                  abs(old.width-new.width) < 0.5, abs(old.height-new.height) < 0.5 else { continue }
            let dx = new.midX-old.midX, dy = new.midY-old.midY
            if abs(dx)+abs(dy) < 0.01 { continue }
            for slot in renderSlots where slot.category == category {
                if let rect = morph.startRects[slot.id] { morph.startRects[slot.id] = rect.offsetBy(dx: dx, dy: dy) }
                if let rect = renderRects[slot.id] { renderRects[slot.id] = rect.offsetBy(dx: dx, dy: dy) }
                if let rect = morph.endRects[slot.id] { morph.endRects[slot.id] = rect.offsetBy(dx: dx, dy: dy) }
            }
        }
        for slot in morph.targetSlots {
            if let rect = rects[slot.id] { morph.endRects[slot.id] = rect }
        }
        inventoryMorph = morph
    }

    func setRects(_ rects: [String: CGRect]) {
        guard slotRects != rects else { return }
        let previous = slotRects
        slotRects = rects; viewport = rects["__viewport"] ?? .zero
        updateInventoryLayout(rects, previous: previous)
        renderRequested?()
    }
    func advanceRotation(_ elapsed: TimeInterval) {
        guard isVisible else { return }
        rotationTime += min(0.1, max(0, elapsed))
    }
    func setPresented(_ value: Bool) {
        guard presented != value else { return }
        presented = value; selectedSlotID = nil; transition?.cancel()
        let from = progress; let to: Float = value ? 1 : 0
        transition = Task { @MainActor [weak self] in
            let start = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled, let self {
                let t = Float(min(1, (ProcessInfo.processInfo.systemUptime - start) / 1.1))
                let eased = t*t*(3-2*t)
                self.progress = from + (to-from)*eased
                self.renderRequested?()
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }
}

private struct TechnicalPURectPreference: PreferenceKey {
    nonisolated static var defaultValue: [String: CGRect] { [:] }
    nonisolated static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}
@MainActor struct TechnicalPUInventoryOverlay: View {
    @ObservedObject var state: TechnicalPUInventoryState
    var timelineInset: CGFloat = 0
    let teamColor: Color
    @ScaledMetric(relativeTo: .caption) private var columnTitleHeight: CGFloat = 18
    var body: some View {
        GeometryReader { geometry in
            let carHeight = TechnicalPUInventoryLayout.carHeight(size: geometry.size, isDuo: state.usesDuoLayout)
            // Extend the inventory down to the top of the camera-aligned car.
            // Keep a small gap instead of reserving a whole quarter of the view.
            let carBand = carHeight * 0.34 + TechnicalPUInventoryLayout.bottomPadding + geometry.size.width * TechnicalPUInventoryLayout.carWidthFraction(isDuo: state.usesDuoLayout) * 0.12 + 10
            let topHeight = max(80, geometry.size.height - carBand)
            let spacing: CGFloat = state.usesDuoLayout ? 6 : 12
            let contentWidth = max(1, geometry.size.width - timelineInset - 16)
            // Three full columns plus half of the fourth, with the first inset.
            let columnCount = CGFloat(TechnicalPUInventoryCategory.allCases.count)
            let columnWidth = state.usesDuoLayout
                ? max(72, (contentWidth - 16 - spacing * (columnCount - 1)) / columnCount)
                : max(60, (contentWidth - 16 - spacing * 3) / 3.5)
            // Sur Duo, la hauteur de chaque cellule est ajustée au nombre
            // de pièces de sa colonne : aucun plafond fixe ne laisse de vide.
            let slotHeight = state.usesDuoLayout
                ? topHeight
                : max(64, min(140, columnWidth * 0.90))
            VStack(spacing: 10) {
                if state.teamDrivers.isEmpty {
                    if state.isLoading || state.isCalendarLoading {
                        TechnicalPULoadingMark()
                    } else {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(state.error ?? state.calendarError ?? TechnicalL10n.string("Usage unavailable"))
                    }
                } else {
                    ScrollView(.horizontal) {
                        HStack(alignment: .bottom, spacing: spacing) {
                            ForEach(TechnicalPUInventoryCategory.allCases) { category in
                                column(category, width: columnWidth, preferredSlotHeight: slotHeight,
                                       height: max(24, topHeight - 2))
                            }
                        }
                        .padding(.horizontal, state.usesDuoLayout ? 8 : 16).padding(.top, 2)
                    }.appScrollHaptics(axis: .horizontal)
                    .scrollIndicators(.hidden)
                    .scrollDisabled(state.usesDuoLayout
                        && columnWidth * columnCount + spacing * (columnCount - 1) + 16 <= contentWidth + 0.5)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(key: TechnicalPURectPreference.self,
                                value: ["__viewport": proxy.frame(in: .named("technical-car-area"))])
                        }
                    }
                }
            }
            .frame(width: contentWidth)
            .padding(.leading, timelineInset + 8)
            .frame(height: topHeight, alignment: .top)
            .opacity(Double(min(1, max(0, (state.progress - 0.25) / 0.5))))
            .allowsHitTesting(state.progress > 0.9)
            .onPreferenceChange(TechnicalPURectPreference.self) { rects in
                Task { @MainActor in state.setRects(rects) }
            }
        }
    }
    private func column(_ category: TechnicalPUInventoryCategory, width: CGFloat,
                        preferredSlotHeight: CGFloat, height: CGFloat) -> some View {
        let values = state.slots.filter { $0.category == category }
        let contentHeight = max(1, height - columnTitleHeight - 4)
        let count = max(1, values.count)
        let rowGap = min(CGFloat(3), contentHeight / CGFloat(count * 8))
        // Fit each column independently, with no minimum row height that could
        // reintroduce overflow. A larger allocation only shrinks this column.
        let fittedHeight = max(0, (contentHeight - rowGap * CGFloat(count - 1)) / CGFloat(count))
        let slotHeight = min(preferredSlotHeight, fittedHeight)
        return VStack(spacing: 4) {
            Text(category.title).font(.caption.weight(.semibold)).lineLimit(1)
                .frame(height: columnTitleHeight)
            VStack(spacing: rowGap) {
                    ForEach(values.reversed()) { slot in
                        Button { AppHaptics.shared.play(.tap); state.selectedSlotID = slot.id } label: {
                            Color.clear
                                .frame(width: width, height: slotHeight)
                                .contentShape(Rectangle())
                                .background {
                                    GeometryReader { proxy in
                                        Color.clear.preference(key: TechnicalPURectPreference.self,
                                            value: [slot.id: proxy.frame(in: .named("technical-car-area"))])
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .allowsHitTesting(!state.isMorphing)
                        .popover(isPresented: dateBinding(for: slot), attachmentAnchor: .rect(.bounds)) {
                            // The native popover supplies the single glass surface.
                            // Adding glassEffect here would create a nested bubble.
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 7) {
                                    Text(slot.category.rawValue).font(.headline)
                                    Text("#\(slot.number)").font(.headline.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Text(slot.category.fullName)
                                    .font(.subheadline).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Divider()
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(TechnicalL10n.string("First installation"))
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text(dateLabel(slot)).font(.subheadline.monospacedDigit())
                                }
                            }
                                .frame(width: 240, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(16)
                                .presentationCompactAdaptation(.popover)
                        }
                        .accessibilityLabel(TechnicalL10n.format("%@ #%lld, %@", category.rawValue, Int64(slot.number), slot.used ? TechnicalL10n.string("used") : TechnicalL10n.string("unused")))
                    }
                }
            .frame(height: contentHeight, alignment: .bottom)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: TechnicalPURectPreference.self,
                        value: ["__viewport-" + category.rawValue: proxy.frame(in: .named("technical-car-area"))])
                }
            }
        }
        .frame(width: width, height: height, alignment: .top)
    }
    private func dateBinding(for slot: TechnicalPUInventorySlot) -> Binding<Bool> {
        Binding(get: { state.selectedSlotID == slot.id }, set: { presented in
            if !presented, state.selectedSlotID == slot.id { state.selectedSlotID = nil }
        })
    }
    private func dateLabel(_ slot: TechnicalPUInventorySlot) -> String {
        if !slot.used { return TechnicalL10n.string("Not installed") }
        if let date = slot.firstUseDate { return date.formatted(.dateTime.day().month().year().locale(TechnicalL10n.locale)) }
        return "— / — / —"
    }
}
