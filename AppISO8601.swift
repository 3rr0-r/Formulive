//
//  AppISO8601.swift
//  Formulive
//
//  Lecture rapide des horodatages ISO 8601 du serveur. `ISO8601DateFormatter` coûte plusieurs microsecondes
//  par lecture (et des dizaines de microsecondes à créer) : les flux de position et de chronométrage en lisent
//  des dizaines de milliers, et `Session.dateStart` en créait un à chaque accès.
//

import Foundation

nonisolated enum AppISO8601 {
    /// `2026-10-11T13:00:00Z`, `2026-10-11T13:00:00.123Z`, `2026-10-11T15:00:00.123456+02:00` (aussi `+0200` et `+02`).
    /// Sans décalage horaire le texte est refusé, comme `.withInternetDateTime` ; `assumeUTC` le lit en UTC
    /// (tours à venir du calendrier LiveTiming, publiés sans décalage).
    static func parse(_ text: String, assumeUTC: Bool = false) -> Date? {
        var text = text
        return text.withUTF8 { parse(utf8: $0, assumeUTC: assumeUTC) }
    }

    private static let powersOfTen: [Double] = [1, 10, 100, 1_000, 10_000, 100_000, 1_000_000, 10_000_000, 100_000_000, 1_000_000_000]

    private static func parse(utf8 b: UnsafeBufferPointer<UInt8>, assumeUTC: Bool) -> Date? {
        let count = b.count
        guard count >= 19, b[4] == 45, b[7] == 45, b[10] == 84, b[13] == 58, b[16] == 58 else { return nil } // - - T : :
        func number(_ start: Int, _ length: Int) -> Int? {
            var value = 0
            for index in start..<(start + length) {
                let digit = Int(b[index]) - 48
                guard digit >= 0, digit <= 9 else { return nil }
                value = value * 10 + digit
            }
            return value
        }
        guard let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
              let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2),
              year >= 1, (1...12).contains(month), hour < 24, minute < 60, second < 60,
              day >= 1, day <= daysInMonth(year: year, month: month) else { return nil }
        var index = 19
        var fraction = 0.0
        if index < count, b[index] == 46 { // .
            index += 1
            let first = index
            var digits = 0
            var value = 0
            while index < count, b[index] >= 48, b[index] <= 57 {
                if digits < 9 { value = value * 10 + Int(b[index] - 48); digits += 1 }
                index += 1
            }
            guard index > first else { return nil }
            fraction = Double(value) / powersOfTen[digits]
        }
        var offset = 0
        if index == count {
            guard assumeUTC else { return nil }
        } else if b[index] == 90, index + 1 == count { // Z
        } else if b[index] == 43 || b[index] == 45, let hours = number(index + 1, 2), hours < 24 {
            // ±hh:mm, ±hhmm ou ±hh
            let rest = count - index
            var minutes = 0
            if rest == 6, b[index + 3] == 58, let value = number(index + 4, 2) { minutes = value }
            else if rest == 5, let value = number(index + 3, 2) { minutes = value }
            else if rest != 3 { return nil }
            guard minutes < 60 else { return nil }
            offset = (hours * 3600 + minutes * 60) * (b[index] == 45 ? -1 : 1)
        } else {
            return nil
        }
        let seconds = daysFromCivil(year: year, month: month, day: day) * 86_400 + hour * 3600 + minute * 60 + second - offset
        return Date(timeIntervalSince1970: Double(seconds) + fraction)
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// Jours depuis 1970-01-01 (algorithme « days from civil » de Howard Hinnant).
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }
}

nonisolated extension Dictionary {
    /// Comme `Dictionary(uniqueKeysWithValues:)`, mais une clé en double garde la dernière valeur au lieu de planter l'app :
    /// les lignes viennent du serveur et rien n'y garantit l'unicité.
    init<S: Sequence>(lastWins pairs: S) where S.Element == (Key, Value) {
        self.init(pairs, uniquingKeysWith: { _, last in last })
    }
}
