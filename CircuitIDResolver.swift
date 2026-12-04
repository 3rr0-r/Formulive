import Foundation

/// Shared by circuit screens and future loaders. No circuit-specific aliases.
struct CircuitIdentityDescriptor {
    var names: [String] = []
    var events: [String] = []
    var circuitKey: Int? = nil
    var meetingKey: Int? = nil
    var year: Int? = nil
}

enum CircuitIdentityResolver {
    /// Un même circuit sous deux noms selon l'année (clé 70 : « Yas Island » 2019-2025, « Yas Marina » 2018 et 2026).
    nonisolated private static let nameAliases = ["yasmarina": "yasisland"]

    nonisolated static func normalized(_ value: String) -> String {
        let name = value.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                 locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber }
        return nameAliases[name] ?? name
    }

    nonisolated private static func eventWords(_ value: String) -> Set<String> {
        let words = value.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                  locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
        let generic: Set<String> = ["formula", "formule", "1", "f1", "fia", "grand", "prix", "gp", "de", "du", "the", "in", "of"]
        return Set(words.filter { !$0.isEmpty && !$0.allSatisfy(\.isNumber) && !generic.contains($0) })
    }

    /// Identifiers are authoritative. Event fallback is restricted to the same
    /// season: a Grand Prix can move to another physical circuit across years.
    static func score(_ query: CircuitIdentityDescriptor, _ candidate: CircuitIdentityDescriptor) -> Int? {
        if let expected = query.circuitKey, let actual = candidate.circuitKey {
            guard expected == actual else { return nil }
            return 400
        }
        if query.year == candidate.year, query.year != nil,
           let expected = query.meetingKey, let actual = candidate.meetingKey {
            guard expected == actual else { return nil }
            return 350
        }
        let queryNames = Set(query.names.map(normalized).filter { !$0.isEmpty })
        let candidateNames = Set(candidate.names.map(normalized).filter { !$0.isEmpty })
        if !queryNames.isDisjoint(with: candidateNames) { return 300 }
        guard let year = query.year, candidate.year == year else { return nil }
        let queryEvents = query.events.map(eventWords).filter { !$0.isEmpty }
        let candidateEvents = candidate.events.map(eventWords).filter { !$0.isEmpty }
        if queryEvents.contains(where: { a in candidateEvents.contains(where: { a == $0 }) }) { return 200 }
        // Accept sponsors / "in <country>" around the actual GP name. A common
        // word alone is insufficient unless it is the full event identifier.
        if queryEvents.contains(where: { a in candidateEvents.contains(where: { b in a.isSubset(of: b) || b.isSubset(of: a) }) }) {
            return 100
        }
        return nil
    }

    /// Only a unique winning identity is accepted; array order never decides.
    static func uniqueMatch<T>(_ query: CircuitIdentityDescriptor, in candidates: [T],
                               identity: (T) -> CircuitIdentityDescriptor) -> T? {
        let ranked = candidates.compactMap { candidate -> (T, Int)? in
            score(query, identity(candidate)).map { (candidate, $0) }
        }
        guard let highest = ranked.map({ $0.1 }).max() else { return nil }
        let winners = ranked.filter { $0.1 == highest }
        return winners.count == 1 ? winners[0].0 : nil
    }
}
