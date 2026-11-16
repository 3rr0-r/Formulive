import SwiftUI
import Observation

nonisolated struct CircuitGridEntry: Identifiable, Sendable {
    let position: Int
    let number: Int
    let name: String
    let acronym: String
    let teamColour: String?
    var id: Int { number }
}

nonisolated struct CircuitGridSnapshot: Sendable {
    let revision: UUID
    let entries: [CircuitGridEntry]
    let selectedDriver: Int?
    var tourReplay: Int = 0
    let legacy: CircuitLegacyGridBridge
}

@MainActor @Observable
final class CircuitGridPresentation {
    let legacy = CircuitLegacyGridBridge()
    var session: CircuitSessionOption?
    var entries: [CircuitGridEntry] = []
    var revision = UUID()
    var selectionID = UUID()
    var selectedDriver: Int?
    var tourReplay = 0
    var loading = false
    var preparing = false
    var error: String?
    var loadedSession: Int?
    var retry = 0
    var scope: CircuitDataRequestScope?

    var snapshot: CircuitGridSnapshot? {
        guard session != nil else { return nil }
        return CircuitGridSnapshot(revision: revision, entries: entries, selectedDriver: selectedDriver, tourReplay: tourReplay, legacy: legacy)
    }
    func clear() {
        scope?.cancel(); scope = nil
        legacy.clear()
        session = nil; entries = []; selectedDriver = nil; loadedSession = nil
        error = nil; loading = false; preparing = false; revision = UUID(); selectionID = UUID()
    }
}

extension CircuitView {
    // Pair by meeting and session type, never by a circuit-name alias.
    func qualifyingForGrid(_ race: CircuitSessionOption) -> CircuitSessionOption? {
        let qualifyingNames = race.session_name.lowercased() == "sprint"
            ? ["sprint qualifying", "sprint shootout"] : ["qualifying"]
        return circuitSessions.last {
            $0.meeting_key == race.meeting_key && qualifyingNames.contains($0.session_name.lowercased())
                && $0.is_cancelled != true
        }
    }
    func hasGridEntry(_ session: CircuitSessionOption) -> Bool {
        ["race", "sprint"].contains(session.session_name.lowercased()) && qualifyingForGrid(session) != nil
    }
    func gridIsAvailable(_ session: CircuitSessionOption, at date: Date) -> Bool {
        guard circuitBrowsingYear == 2026, displayedCircuit?.metadata.year == 2026, session.is_cancelled != true,
              let qualifying = qualifyingForGrid(session), let end = qualifying.endDate else { return false }
        return end <= date
    }
    func selectCircuitGrid(_ race: CircuitSessionOption) {
        guard gridIsAvailable(race, at: Date()), !isCircuitTransitioning else { return }
        if gridPresentation.session?.id == race.id {
            gridPresentation.selectedDriver = nil
            return
        }
        cancelPlaybackLoads()
        selectedCircuitSessionKey = nil
        returnToCircuitOverview(animated: false)
        gridPresentation.clear()
        gridPresentation.session = race
        // Keep the circuit renderer, its sunlight, terrain and street lights.
        prototype3DEnabled = true
        prototype3DError = nil
        prototype3DWasRequested = true
        if circuitSceneMode != .threeD && circuitSceneMode != .revealingThreeD {
            circuitSceneMode = .preparingThreeD
        }
    }

    func loadCircuitGrid() async {
        guard let session = gridPresentation.session else { return }
        if gridPresentation.loadedSession == session.id, !gridPresentation.entries.isEmpty { return }
        let selection = gridPresentation.selectionID
        gridPresentation.loading = true
        gridPresentation.error = nil
        defer { if gridPresentation.selectionID == selection { gridPresentation.loading = false } }
        // At most one complete restart when the existing router switches source.
        // Never combine an archive grid with drivers from another source.
        for attempt in 0..<2 {
            let scope = CircuitDataRequestScope()
            gridPresentation.scope = scope
            await CircuitLocalHTTP.shared.beginSession(network: scope.network, session: session.id, selection: selection)
            do {
                let service = CircuitFollowTimingService(network: scope.network)
                let gridURL = try CircuitLocalURL.make(base: CircuitOpenF1Config.baseURL,endpoint: "starting_grid",
                    filters: [URLQueryItem(name: "session_key",value: String(session.id))])
                let rows = try await CircuitLocalHTTP.shared.decoded([CircuitLegacyStartingGridWire].self,
                    url: gridURL,network: scope.network)
                let drivers = try await service.drivers(session: session.id,
                    baseURL: CircuitOpenF1Config.baseURL, token: CircuitOpenF1Config.accessToken)
                try Task.checkCancellation()
                guard gridPresentation.session?.id == session.id, gridPresentation.scope?.id == scope.id else {
                    scope.cancel(); await CircuitLocalHTTP.shared.endSession(network: scope.network); return
                }
                let metadata = Dictionary(drivers.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
                var seenDrivers = Set<Int>(), seenPositions = Set<Int>()
                let entries = rows.sorted { $0.position < $1.position }.compactMap { row -> CircuitGridEntry? in
                    // position 0 is a pit-lane start, not an occupied grid box.
                    guard row.position > 0, row.position <= 30,
                          seenDrivers.insert(row.driver_number).inserted,
                          seenPositions.insert(row.position).inserted else { return nil }
                    let driver = metadata[row.driver_number]
                    return CircuitGridEntry(position: row.position, number: row.driver_number,
                        name: driver?.full_name ?? "#\(row.driver_number)",
                        acronym: driver?.name_acronym ?? "#\(row.driver_number)", teamColour: driver?.team_colour)
                }
                guard !entries.isEmpty else { throw CircuitGridError.unavailable }
                let legacyGrid = entries.map { entry in
                    let duration = rows.first { $0.driver_number == entry.number && $0.position == entry.position }?.lap_duration
                    return StartingGrid(position: entry.position,driverNumber: entry.number,lapDuration: duration,
                        meetingKey: session.meeting_key,sessionKey: session.id)
                }
                let legacyDrivers = drivers.map {
                    Driver(driverNumber: $0.driver_number,fullName: $0.full_name ?? "#\($0.driver_number)",
                        teamName: $0.team_name ?? "",teamColour: $0.team_colour ?? "A0A0A0")
                }
                gridPresentation.legacy.configure(session: session.id,grid: legacyGrid,drivers: legacyDrivers,
                    lengthKm: (displayedCircuit?.track.officialLengthMeters ?? 5000)/1000)
                gridPresentation.legacy.modelReady = { gridPresentation.preparing = false }
                gridPresentation.preparing = true
                gridPresentation.entries = entries
                gridPresentation.loadedSession = session.id
                gridPresentation.revision = UUID()
                gridPresentation.scope = nil
                scope.cancel(); await CircuitLocalHTTP.shared.endSession(network: scope.network)
                return
            } catch {
                let restart = await CircuitLocalHTTP.shared.needsSourceRestart(network: scope.network)
                scope.cancel(); await CircuitLocalHTTP.shared.endSession(network: scope.network)
                guard !Task.isCancelled, gridPresentation.session?.id == session.id,
                      gridPresentation.scope?.id == scope.id else { return }
                gridPresentation.scope = nil
                if restart && attempt == 0 { continue }
                if !(error is CancellationError) { gridPresentation.error = error.localizedDescription }
                return
            }
        }
    }

    @ViewBuilder var circuitGridControls: some View {
        if gridPresentation.session != nil {
            ZStack(alignment: .bottom) {
                if !gridPresentation.legacy.grid.isEmpty {
                    F1ModelView(isActive: isCircuitPageVisible && scenePhase == .active,
                        embedded: gridPresentation.legacy)
                        .id(gridPresentation.legacy.dataRevision)
                        .padding(.bottom,84)
                }
                if gridPresentation.loading || gridPresentation.preparing {
                    HStack(spacing: 8) {
                        CircuitLoadingIndicator(diameter: 22)
                        Text(verbatim: CircuitL10n.text(gridPresentation.loading ? "Downloading starting grid…" : "Preparing…"))
                    }.foregroundStyle(.white).padding(.bottom,110)
                }
                if let error = gridPresentation.error {
                    VStack {
                        Text(verbatim: error).font(.caption).foregroundStyle(.orange)
                        Button(CircuitL10n.text("Retry")) {
                            gridPresentation.error = nil; gridPresentation.loadedSession = nil
                            gridPresentation.retry += 1
                        }
                    }.padding(.bottom,110)
                }
            }
        }
    }

}

private enum CircuitGridError: LocalizedError {
    case unavailable
    var errorDescription: String? { CircuitL10n.text("Starting grid unavailable for this session.") }
}

private nonisolated struct CircuitLegacyStartingGridWire: Decodable, Sendable {
    let driver_number: Int
    let position: Int
    let lap_duration: Double?
}
