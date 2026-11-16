import Foundation

nonisolated struct CircuitDriverAlert: Equatable, Sendable {
    let confirmed: Bool
    let message: String
}
nonisolated struct CircuitRaceControlState: Equatable, Sendable {
    var flag: CircuitRaceFlag?
    var greenSince: TimeInterval?
    var drivers: [Int: CircuitDriverAlert] = [:]
    var trackLimitCounts: [Int: Int] = [:]
    var pendingPenaltySeconds: [Int: Int] = [:]
}
nonisolated struct CircuitRaceControlWire: Decodable, Sendable {
    let date: String
    let message: String
    let category: String?
    let flag: String?
    let scope: String?
    let sector: Int?
    let driver_number: Int?
    let status: String?
}
nonisolated struct CircuitRaceControlEvent: Sendable {
    let time: TimeInterval
    let wire: CircuitRaceControlWire
}
nonisolated enum CircuitDecisionKind: Equatable, Sendable { case incident, trackLimits }
nonisolated struct CircuitPenaltyMessage: Identifiable, Equatable, Sendable {
    let time: TimeInterval
    let message: String
    let drivers: [Int]
    let confirmed: Bool
    let resolved: Bool
    let kind: CircuitDecisionKind
    let statusTitle: String
    let reason: String
    var isTrackLimits: Bool { kind == .trackLimits }
    var id: String { "\(time)|\(drivers.map(String.init).joined(separator: ","))|\(message)" }
}

private nonisolated final class CircuitDecisionRegexes: @unchecked Sendable {
    let values: [String: NSRegularExpression]
    init() {
        let patterns = [
            #"\b(\d{1,3})\s*\([A-Z]{2,4}\)"#,
            #"\bCARS?\s+((?:\d{1,3}\s*(?:\([A-Z]{2,4}\))?)(?:\s*(?:,|AND|&|/)\s*\d{1,3}\s*(?:\([A-Z]{2,4}\))?)*)"#,
            #"\b(\d{1,3})\b"#,
            #"\bTURN\s+(\d+)"#,
            #"\bLAP\s*[:#]?\s*(\d+)\b"#,
            #"\bLAP TIME\s+(\d+:\d{2}(?:\.\d+)?)"#,
            #"\b(\d+)\s*(?:SECOND|SECONDS|SEC|SECS)\s+(?:TIME\s+)?PENALTY\b"#
        ]
        values = Dictionary(uniqueKeysWithValues: patterns.compactMap { pattern in
            (try? NSRegularExpression(pattern: pattern)).map { (pattern, $0) }
        })
    }
}
nonisolated enum CircuitDecisionParser {
    private static let regexes = CircuitDecisionRegexes()

    static func captures(_ expression: String, _ text: String) -> [String] {
        guard let regex = regexes.values[expression] else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            guard let range = Range($0.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
    }
    static func drivers(_ wire: CircuitRaceControlWire) -> [Int] {
        let text = wire.message.uppercased()
        var numbers = Set(captures(#"\b(\d{1,3})\s*\([A-Z]{2,4}\)"#, text).compactMap(Int.init))
        for clause in captures(#"\bCARS?\s+((?:\d{1,3}\s*(?:\([A-Z]{2,4}\))?)(?:\s*(?:,|AND|&|/)\s*\d{1,3}\s*(?:\([A-Z]{2,4}\))?)*)"#, text) {
            numbers.formUnion(captures(#"\b(\d{1,3})\b"#, clause).compactMap(Int.init))
        }
        if let number = wire.driver_number { numbers.insert(number) }
        return numbers.filter { $0 > 0 }.sorted()
    }
    static func isTrackLimits(_ text: String) -> Bool {
        text.contains("TRACK LIMIT") || text.contains("TRACK-LIMIT")
    }
    static func isReview(_ text: String) -> Bool {
        ["NOTED", "UNDER REVIEW", "UNDER INVESTIGATION", "WILL BE INVESTIGATED"].contains { text.contains($0) }
    }
    static func isCleared(_ text: String) -> Bool {
        ["NO FURTHER", "NO ACTION", "NOT INVESTIGATED", "NO INVESTIGATION NECESSARY", "WILL NOT BE INVESTIGATED"].contains { text.contains($0) }
    }
    static func isDecision(_ text: String, flag: String?) -> Bool {
        (text.contains("PENALTY") && !text.contains("PENALTY SERVED"))
            || text.contains("DISQUALIFIED") || text.contains("WARNING") || text.contains("REPRIMAND")
            || (flag ?? "").uppercased() == "BLACK AND WHITE"
    }
    static func penaltySeconds(_ text: String) -> Int? {
        captures(#"\b(\d+)\s*(?:SECOND|SECONDS|SEC|SECS)\s+(?:TIME\s+)?PENALTY\b"#,
            text.uppercased()).first.flatMap(Int.init)
    }
    static func status(_ text: String, flag: String?) -> String {
        if text.contains("REINSTATED") { return "Reinstated" }
        if text.contains("PENALTY SERVED") { return "Penalty served" }
        if text.contains("NO FURTHER INVESTIGATION") { return "No further investigation" }
        if text.contains("NO FURTHER") { return "No further action" }
        if text.contains("NO INVESTIGATION NECESSARY") { return "No investigation necessary" }
        if text.contains("WILL NOT BE INVESTIGATED") { return "Not investigated" }
        if text.contains("NO ACTION") { return "No action" }
        if text.contains("NOT INVESTIGATED") { return "Not investigated" }
        if text.contains("DISQUALIFIED") { return "Disqualified" }
        if let seconds = captures(#"\b(\d+)\s*(?:SECOND|SECONDS|SEC|SECS)\s+(?:TIME\s+)?PENALTY\b"#, text).first {
            return "\(seconds)s penalty"
        }
        if text.contains("DRIVE THROUGH") || text.contains("DRIVE-THROUGH") { return "Drive-through penalty" }
        if text.contains("PENALTY") { return "Penalty" }
        if text.contains("BLACK AND WHITE") || (flag ?? "").uppercased() == "BLACK AND WHITE" { return "Black and white flag" }
        if text.contains("REPRIMAND") { return "Reprimand" }
        if text.contains("WARNING") { return "Warning" }
        if text.contains("DELETED") { return "Lap time deleted" }
        if text.contains("WILL BE INVESTIGATED") { return "To be investigated" }
        if text.contains("UNDER INVESTIGATION") { return "Under investigation" }
        if text.contains("UNDER REVIEW") { return "Under review" }
        if text.contains("NOTED") { return "Noted" }
        return "Reported"
    }
    static func reason(_ text: String, trackLimits: Bool) -> String {
        if trackLimits {
            var parts = ["Track limits"]
            if let turn = captures(#"\bTURN\s+(\d+)"#, text).first { parts.append("Turn \(turn)") }
            if let lap = captures(#"\bLAP\s*[:#]?\s*(\d+)\b"#, text).first { parts.append("Lap \(lap)") }
            return parts.joined(separator: " · ")
        }
        let statuses = [
            "WILL NOT BE INVESTIGATED", "NO FURTHER INVESTIGATION NECESSARY", "NO FURTHER INVESTIGATION", "NO FURTHER ACTION", "NO ACTION", "NOT INVESTIGATED",
            "UNDER INVESTIGATION", "WILL BE INVESTIGATED", "UNDER REVIEW", "NOTED",
            "NO INVESTIGATION NECESSARY",
            "PENALTY SERVED", "REPRIMAND", "WARNING", "DISQUALIFIED"
        ]
        var result = text
        // Vehicle identifiers are already shown in the heading.
        for clause in captures(#"\bCARS?\s+((?:\d{1,3}\s*(?:\([A-Z]{2,4}\))?)(?:\s*(?:,|AND|&|/)\s*\d{1,3}\s*(?:\([A-Z]{2,4}\))?)*)"#, text) {
            result = result.replacingOccurrences(of: "CARS " + clause, with: "")
                .replacingOccurrences(of: "CAR " + clause, with: "")
        }
        result = result.replacingOccurrences(of: "INCIDENT INVOLVING", with: "")
        for status in statuses { result = result.replacingOccurrences(of: status, with: "") }
        result = result.replacingOccurrences(of: #"\b\d+\s*(?:SECOND|SECONDS|SEC|SECS)\s+(?:TIME\s+)?PENALTY\b"#,
            with: "", options: .regularExpression)
        let parts = result.components(separatedBy: " - ").map {
            $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-:,&")))
                .replacingOccurrences(of: #"^\s*(?:AND|&)\s+"#, with: "", options: .regularExpression)
        }.filter { !$0.isEmpty }
        return (parts.isEmpty ? "Race incident" : parts.joined(separator: " · ")).capitalized
    }
}

/// Count occurrences, not warnings or follow-up penalty messages. A reinstated
/// lap removes matching deletions; duplicate notifications cannot add a slot.
nonisolated struct CircuitTrackLimitLedger {
    struct Reference {
        let lap: String?
        let lapTime: String?
        let turn: String?
        init(lap: String?, lapTime: String?, turn: String?) {
            self.lap = lap; self.lapTime = lapTime; self.turn = turn
        }
        init(_ text: String) {
            lap = CircuitDecisionParser.captures(#"\bLAP\s*[:#]?\s*(\d+)\b"#, text).first
            lapTime = CircuitDecisionParser.captures(#"\bLAP TIME\s+(\d+:\d{2}(?:\.\d+)?)"#, text).first
            turn = CircuitDecisionParser.captures(#"\bTURN\s+(\d+)"#, text).first
        }
    }
    private var occurrences: [Int: [String: Reference]] = [:]
    private var order: [Int: [String]] = [:]
    private var known: [Int: [String: Reference]] = [:]
    private var reviews: [Int: [String: Reference]] = [:]
    var counts: [Int: Int] { occurrences.mapValues(\.count).filter { $0.value > 0 } }

    func matchingKeys(driver: Int, reference: Reference) -> [String] {
        guard reference.lap != nil || reference.lapTime != nil else { return [] }
        return (occurrences[driver] ?? [:]).compactMap { key, stored in
            let sameLap = reference.lap.map { $0 == stored.lap } == true
                || reference.lapTime.map { $0 == stored.lapTime } == true
            let sameTurn = reference.turn == nil || stored.turn == nil || reference.turn == stored.turn
            return sameLap && sameTurn ? key : nil
        }
    }
    private func reviewKey(_ reference: Reference) -> String {
        (reference.lap.map { "lap:" + $0 } ?? reference.lapTime.map { "time:" + $0 } ?? "?")
            + "|turn:" + (reference.turn ?? "?")
    }
    private func reviewedReference(driver: Int, reference: Reference) -> Reference? {
        let candidates = (reviews[driver] ?? [:]).values.filter { stored in
            if let turn = reference.turn, let storedTurn = stored.turn, turn != storedTurn { return false }
            if reference.lap != nil || reference.lapTime != nil {
                return (reference.lap != nil && reference.lap == stored.lap)
                    || (reference.lapTime != nil && reference.lapTime == stored.lapTime)
            }
            return reference.turn == nil || reference.turn == stored.turn
        }
        // Never guess between different investigations when no lap is given.
        return candidates.count == 1 ? candidates.first : nil
    }
    func hasDecisionReference(driver: Int, reference: Reference) -> Bool {
        !matchingKeys(driver: driver, reference: reference).isEmpty
            || reviewedReference(driver: driver, reference: reference) != nil
    }
    mutating func noteReview(driver: Int, reference: Reference) {
        let key = reviewKey(reference)
        reviews[driver, default: [:]][key] = reference
    }
    mutating func completeReview(driver: Int, reference: Reference) {
        if let reviewed = reviewedReference(driver: driver, reference: reference) {
            let key = reviewKey(reviewed)
            reviews[driver]?[key] = nil
        }
    }
    mutating func restore(driver: Int, reference: Reference) {
        for key in matchingKeys(driver: driver, reference: reference) { occurrences[driver]?[key] = nil }
    }
    mutating func clearDecision(driver: Int, reference: Reference, explicitTrackLimits: Bool) {
        let reviewed = reviewedReference(driver: driver, reference: reference)
        let resolved = Reference(lap: reference.lap ?? reviewed?.lap,
            lapTime: reference.lapTime ?? reviewed?.lapTime, turn: reference.turn ?? reviewed?.turn)
        if resolved.lap != nil || resolved.lapTime != nil {
            restore(driver: driver, reference: resolved)
        } else if let turn = resolved.turn, explicitTrackLimits || reviewed != nil {
            // A final message often gives only the turn. Remove the latest
            // matching occurrence, not every infringement at this corner.
            if let key = (order[driver] ?? []).reversed().first(where: {
                known[driver]?[$0]?.turn == turn
            }) { occurrences[driver]?[key] = nil }
        }
        if let reviewed {
            let key = reviewKey(reviewed)
            reviews[driver]?[key] = nil
        }
    }
    mutating func record(driver: Int, reference: Reference, fallback: String) {
        let identity = reference.lap.map { "lap:\($0)" } ?? reference.lapTime.map { "time:\($0)" } ?? fallback
        let key = identity + "|turn:" + (reference.turn ?? "?")
        if known[driver]?[key] == nil { order[driver, default: []].append(key) }
        known[driver, default: [:]][key] = reference
        occurrences[driver, default: [:]][key] = reference
    }

}


/// Built only when control messages or pit data change. Playback reads one
/// snapshot by binary search, including when seeking backwards.
nonisolated struct CircuitTimePenaltyHistory: Sendable {
    struct Frame: Sendable {
        let time: TimeInterval
        let seconds: [Int: Int]
    }
    let frames: [Frame]

    init(messages: [CircuitPenaltyMessage], pits: [CircuitPitEvent]) {
        struct Action {
            let time: TimeInterval
            let driver: Int
            let seconds: Int? // nil clears penalties at pit entry / official service.
            let order: Int
        }
        var actions: [Action] = []
        for message in messages {
            let text = message.message.uppercased()
            let clear = text.contains("PENALTY SERVED")
            let seconds = clear ? nil : CircuitDecisionParser.penaltySeconds(text)
            guard clear || (message.confirmed && !message.resolved && (seconds ?? 0) > 0) else { continue }
            for driver in message.drivers {
                actions.append(Action(time: message.time, driver: driver, seconds: seconds, order: 0))
            }
        }
        // A pass counts even without a stop. Use entry, not the later pit exit.
        for pit in pits {
            actions.append(Action(time: pit.entryTime ?? pit.time, driver: pit.driver, seconds: nil, order: 1))
        }
        let sorted = actions.enumerated().sorted {
            if $0.element.time != $1.element.time { return $0.element.time < $1.element.time }
            if $0.element.order != $1.element.order { return $0.element.order < $1.element.order }
            return $0.offset < $1.offset
        }
        var pending: [Int: Int] = [:]
        var frames: [Frame] = []
        for (_, action) in sorted {
            if let seconds = action.seconds { pending[action.driver, default: 0] += seconds }
            else { pending[action.driver] = nil }
            if pending != frames.last?.seconds { frames.append(Frame(time: action.time, seconds: pending)) }
        }
        self.frames = frames
    }

    func seconds(at time: TimeInterval) -> [Int: Int] {
        var lo = 0, hi = frames.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if frames[mid].time <= time { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 ? frames[lo - 1].seconds : [:]
    }
}

nonisolated struct CircuitRaceControlHistory: Sendable {
    struct Frame: Sendable { let time: TimeInterval; let state: CircuitRaceControlState }
    let frames: [Frame]
    let messages: [CircuitPenaltyMessage]
    let incidentMessages: [CircuitPenaltyMessage]
    let messagesByDriver: [Int: [CircuitPenaltyMessage]]
    private var timePenalties: CircuitTimePenaltyHistory

    init(events: [CircuitRaceControlEvent], countsTrackLimits: Bool = true) {
        var messages: [CircuitPenaltyMessage] = []
        var seenEvents: Set<String> = []
        var frames: [Frame] = []
        var sectors: [Int: CircuitRaceFlag] = [:]
        var track: CircuitRaceFlag?
        var safety: CircuitRaceFlag?
        var greenSince: TimeInterval?
        var pending: [Int: [String: String]] = [:]
        var confirmed: [Int: [String: String]] = [:]
        var limits = CircuitTrackLimitLedger()
        let sorted = events.enumerated().sorted {
            $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time
        }
        for (_, event) in sorted {
            let eventID = "\(event.time)|\(event.wire.driver_number ?? -1)|\(event.wire.category ?? "")|\(event.wire.flag ?? "")|\(event.wire.scope ?? "")|\(event.wire.sector ?? -1)|\(event.wire.message)"
            guard seenEvents.insert(eventID).inserted else { continue }
            let w = event.wire, text = w.message.uppercased()
            let category = (w.category ?? "").uppercased()
            let scope = (w.scope ?? "").uppercased()
            let status = (w.status ?? "").uppercased()
            if category == "SESSIONSTATUS" {
                if ["ABORTED", "SUSPENDED"].contains(status) || text == "SESSION ABORTED" || text == "SESSION SUSPENDED" { track = .red }
                if status == "STARTED" || text == "SESSION STARTED" {
                    track = .green; sectors = [:]; safety = nil; greenSince = event.time
                }
                if ["FINISHED", "FINALISED", "ENDS"].contains(status) || text == "SESSION FINISHED" {
                    track = .chequered; sectors = [:]; safety = nil
                }
            }
            if category == "SAFETYCAR" || text.contains("SAFETY CAR") || text.contains("VSC ") {
                if text.contains("DEPLOYED") {
                    safety = text.contains("VIRTUAL") || text.contains("VSC") ? .virtualSafetyCar : .safetyCar
                } else if text.contains("ENDED") || status == "ENDED" {
                    safety = nil; track = .green; greenSince = event.time
                }
            }
            // Pit-exit green lights describe a pit signal, not the whole track.
            if category == "FLAG" && scope != "DRIVER" && !text.contains("PIT EXIT") {
                let value: CircuitRaceFlag?
                switch (w.flag ?? "").uppercased() {
                case "YELLOW": value = .yellow
                case "DOUBLE YELLOW": value = .doubleYellow
                case "RED": value = .red
                case "GREEN": value = .green
                case "CHEQUERED": value = .chequered
                default: value = nil
                }
                if scope == "SECTOR", let sector = w.sector {
                    if value == .yellow || value == .doubleYellow { sectors[sector] = value }
                    else if ["CLEAR", "GREEN"].contains((w.flag ?? "").uppercased()) { sectors[sector] = nil }
                } else if scope == "TRACK" {
                    if (w.flag ?? "").uppercased() == "CLEAR" { track = nil; sectors = [:] }
                    else if let value {
                        track = value
                        if value == .green || value == .chequered { sectors = [:]; safety = nil }
                        if value == .green { greenSince = event.time }
                    }
                }
            }
            let numbers = CircuitDecisionParser.drivers(w)
            let reference = CircuitTrackLimitLedger.Reference(text)
            let reinstated = text.contains("REINSTATED")
            let restoredLimit = reinstated && numbers.contains {
                !limits.matchingKeys(driver: $0, reference: reference).isEmpty
            }
            let cleared = CircuitDecisionParser.isCleared(text)
            let explicitTrackLimits = CircuitDecisionParser.isTrackLimits(text)
            // Finals may omit "TRACK LIMITS" but repeat the investigated lap.
            // Without that explicit label, require an unambiguous reference.
            let resolvedLimit = cleared && numbers.contains {
                limits.hasDecisionReference(driver: $0, reference: reference)
            }
            let isTrackLimits = explicitTrackLimits || restoredLimit || resolvedLimit
            let review = CircuitDecisionParser.isReview(text)
            let decision = CircuitDecisionParser.isDecision(text, flag: w.flag)
            let served = text.contains("PENALTY SERVED")
            let deleted = text.contains("DELETED")
            // Flags, pit/session notices and non-track-limit lap deletions are
            // operational messages rather than racing decisions.
            let racingDecision = !numbers.isEmpty && !isTrackLimits
                && !deleted && !reinstated && (review || decision || cleared || served)
            if isTrackLimits && !numbers.isEmpty || racingDecision {
                messages.append(CircuitPenaltyMessage(time: event.time, message: w.message,
                    drivers: numbers, confirmed: decision, resolved: cleared || served || reinstated,
                    kind: isTrackLimits ? .trackLimits : .incident,
                    statusTitle: CircuitDecisionParser.status(text, flag: w.flag),
                    reason: CircuitDecisionParser.reason(text, trackLimits: isTrackLimits)))
            }
            if isTrackLimits {
                for driver in numbers {
                    if reinstated {
                        limits.restore(driver: driver, reference: reference)
                        limits.completeReview(driver: driver, reference: reference)
                    } else if cleared {
                        limits.clearDecision(driver: driver, reference: reference, explicitTrackLimits: explicitTrackLimits)
                    } else if review {
                        limits.noteReview(driver: driver, reference: reference)
                    } else if decision || served {
                        limits.completeReview(driver: driver, reference: reference)
                    } else if deleted || (!decision && !review && !cleared && !served
                        && (reference.lap != nil || reference.turn != nil)) {
                        limits.record(driver: driver, reference: reference, fallback: eventID)
                    }
                }
            } else if racingDecision {
                let key = reference.turn ?? "incident"
                for driver in numbers {
                    if served { confirmed[driver] = nil }
                    if cleared { pending[driver]?[key] = nil }
                    else if decision {
                        pending[driver]?[key] = nil
                        confirmed[driver, default: [:]][key] = w.message
                    } else if review { pending[driver, default: [:]][key] = w.message }
                }
            }
            var state = CircuitRaceControlState()
            state.greenSince = greenSince
            if track == .red { state.flag = .red }
            else if track == .chequered { state.flag = .chequered }
            else if let safety { state.flag = safety }
            else if sectors.values.contains(.doubleYellow) || track == .doubleYellow { state.flag = .doubleYellow }
            else if !sectors.isEmpty || track == .yellow { state.flag = .yellow }
            else { state.flag = track }
            state.trackLimitCounts = countsTrackLimits ? limits.counts : [:]
            for driver in Set(pending.keys).union(confirmed.keys) {
                if let message = confirmed[driver]?.sorted(by: { $0.key < $1.key }).first?.value {
                    state.drivers[driver] = CircuitDriverAlert(confirmed: true, message: message)
                } else if let message = pending[driver]?.sorted(by: { $0.key < $1.key }).first?.value {
                    state.drivers[driver] = CircuitDriverAlert(confirmed: false, message: message)
                }
            }
            if state != frames.last?.state { frames.append(Frame(time: event.time, state: state)) }
        }
        self.frames = frames
        self.messages = messages
        incidentMessages = messages.filter { !$0.isTrackLimits }
        var byDriver: [Int: [CircuitPenaltyMessage]] = [:]
        for message in messages {
            for driver in message.drivers { byDriver[driver, default: []].append(message) }
        }
        messagesByDriver = byDriver
        timePenalties = CircuitTimePenaltyHistory(messages: messages, pits: [])
    }

    func withPitPassages(_ pits: [CircuitPitEvent]) -> Self {
        var copy = self
        copy.timePenalties = CircuitTimePenaltyHistory(messages: messages, pits: pits)
        return copy
    }

    private func prefix(_ items: [CircuitPenaltyMessage], at time: TimeInterval) -> ArraySlice<CircuitPenaltyMessage> {
        var lo = 0, hi = items.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if items[mid].time <= time { lo = mid + 1 } else { hi = mid }
        }
        return items.prefix(lo)
    }
    func messages(at time: TimeInterval) -> ArraySlice<CircuitPenaltyMessage> { prefix(messages, at: time) }
    func incidents(at time: TimeInterval) -> ArraySlice<CircuitPenaltyMessage> { prefix(incidentMessages, at: time) }
    func messages(driver: Int, at time: TimeInterval) -> [CircuitPenaltyMessage] {
        Array(prefix(messagesByDriver[driver] ?? [], at: time))
    }
    func driverMessages(at time: TimeInterval) -> [Int: [CircuitPenaltyMessage]] {
        messagesByDriver.mapValues { Array(prefix($0, at: time)) }
    }
    func state(at time: TimeInterval) -> CircuitRaceControlState {
        var lo = 0, hi = frames.count
        while lo < hi { let mid = (lo + hi) / 2; if frames[mid].time <= time { lo = mid + 1 } else { hi = mid } }
        guard lo > 0 else { return CircuitRaceControlState() }
        var state = frames[lo - 1].state
        state.pendingPenaltySeconds = timePenalties.seconds(at: time)
        // A served time penalty must no longer leave its red icon behind.
        for (driver, alert) in state.drivers {
            if CircuitDecisionParser.penaltySeconds(alert.message) != nil,
               state.pendingPenaltySeconds[driver] == nil { state.drivers[driver] = nil }
        }
        for (driver, seconds) in state.pendingPenaltySeconds {
            state.drivers[driver] = CircuitDriverAlert(confirmed: true, message: "+\(seconds)s pending penalty")
        }
        if state.flag == .green, let since = state.greenSince, time - since > 8 { state.flag = nil }
        return state
    }
}
