import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

enum FormuliveFIACatalog {
    static func load(season: Int, serverURL: URL) async throws -> [FormuliveHomeCircuit] {
        let data: Data
        do { data = try await CircuitFIASync.shared.circuitsData(year: season, base: serverURL.absoluteString) }
        catch is CancellationError { throw CancellationError() }
        catch { return try await loadDocumentCircuits(season: season, serverURL: serverURL) }
        let root = try JSONSerialization.jsonObject(with: data)
        let payload = (root as? [String: Any])?["circuits"] ?? root
        let entries: [(String?, [String: Any])]
        if let list = payload as? [[String: Any]] {
            entries = list.map { (nil, $0) }
        } else if let keyed = payload as? [String: [String: Any]] {
            entries = keyed.keys.sorted().compactMap { key in keyed[key].map { (key, $0) } }
        } else {
            return try await loadDocumentCircuits(season: season, serverURL: serverURL)
        }
        var seen = Set<String>()
        let decoded = entries.compactMap { (key, entry) -> (round: Int?, meeting: Int?, circuit: FormuliveHomeCircuit)? in
            let metadata = entry["metadata"] as? [String: Any] ?? [:]
            let event = string(metadata, "event")
            let circuitName = string(metadata, "circuit")
            let fiaID = event.map { "\(season)|\($0)|\(circuitName ?? "")" }
            let id = fiaID ?? string(entry, "slug", "circuit_slug", "folder", "id", "name") ?? key
            guard let id, !id.isEmpty, seen.insert(id).inserted else { return nil }
            let title = event?.capitalized
                ?? string(entry, "meeting_name", "grand_prix", "name", "circuit_name", "title")
                ?? titleFromFolder(id)
            let subtitle = circuitName ?? string(entry, "location", "city", "country") ?? ""
            let code = string(metadata, "circuit_short_name")
                ?? string(entry, "short_code", "circuit_short_name", "code")
                ?? String(title.prefix(3)).uppercased()
            let track = entry["track"] as? [String: Any]
            let outline = points(entry["points"] ?? entry["centerline"] ?? entry["track"]
                ?? entry["centreline"])
            let geometry = splinePoints(track?["spline"])
            let fallback = outline.isEmpty ? points(track?["points"] ?? track?["coordinates"]) : outline
            let round = (entry["round"] as? Int) ?? (entry["round"] as? String).flatMap(Int.init)
            let info = [
                ("round", "Manche", string(entry, "round")),
                ("country", "Pays", string(entry, "country")),
                ("date", "Date", string(entry, "date", "date_start")),
            ].compactMap { id, label, value in
                value.map { FormuliveHomeCircuit.Information(id: id, label: label, value: $0) }
            }
            return (round, metadata["meeting_key"] as? Int, FormuliveHomeCircuit(id: id, title: title, subtitle: subtitle,
                                               shortCode: code, points: geometry.isEmpty ? fallback : geometry,
                                               information: info,
                                               startsAt: string(entry, "date_start", "date").flatMap(archiveDate),
                                               countryCode: countryCode(for: string(metadata, "country_name", "country")
                                                   ?? string(entry, "country_name", "country") ?? title)
                                                   ?? countryCode(for: subtitle),
                                               fiaDocumentFolder: (entry["source"] as? [String: Any])
                                                   .flatMap { string($0, "grandPrixFolder", "grand_prix_folder") }))
        }
        if decoded.isEmpty {
            return try await loadDocumentCircuits(season: season, serverURL: serverURL)
        }
        let calendar = await meetingCalendar(season: season, serverURL: serverURL)
        let dated = decoded.map { item in
            addingDates(to: item.circuit, key: item.meeting, calendar: calendar)
        }
        // Rounds the FIA catalogue does not hold yet (coming GPs) come from the calendar, without track outline.
        let known = Set(decoded.compactMap { item in
            matchingMeeting(for: item.circuit, key: item.meeting, in: calendar.meetings).map { calendarKey($0.meeting_name) }
        })
        let upcoming = calendar.meetings.filter {
            $0.meeting_name.localizedCaseInsensitiveContains("grand prix") && !known.contains(calendarKey($0.meeting_name))
        }.map { meeting in
            let end = meeting.slots.compactMap { archiveDate($0.date_end ?? $0.date_start) }.max()
            return FormuliveHomeCircuit(id: "calendar|\(season)|\(meeting.meeting_name)", title: meeting.meeting_name,
                subtitle: meeting.circuit_short_name ?? meeting.location ?? "",
                shortCode: String(meeting.meeting_name.prefix(3)).uppercased(), points: [],
                startsAt: meeting.slots.compactMap { archiveDate($0.date_start) }.min() ?? archiveDate(meeting.date_start),
                endsAt: end, countryCode: meeting.country_name.flatMap(countryCode(for:)))
        }
        let rounds = decoded.compactMap { $0.round }
        let ordered = rounds.count == decoded.count
            ? decoded.indices.sorted { rounds[$0] == rounds[$1] ? $0 < $1 : rounds[$0] < rounds[$1] }.map { dated[$0] }
            : chronological(dated)
        return ordered + chronological(upcoming)
    }

    nonisolated private struct Meeting: Decodable, Sendable {
        let meeting_key: Int?
        let meeting_name: String
        let circuit_short_name: String?
        let location: String?
        let country_name: String?
        let date_start: String
        var slots: [Session] = []
        private enum CodingKeys: String, CodingKey {
            case meeting_key, meeting_name, circuit_short_name, location, country_name, date_start
        }
    }

    /// `/v1/calendar` row: the whole season, future GPs included (keys null until LiveTiming publishes them).
    nonisolated private struct CalendarRow: Decodable, Sendable {
        let meeting_key: Int?
        let name: String?
        let event: String?
        let location: String?
        let country_name: String?
        let circuit: String?
        let date_start: String?
        let sessions: [Session]?
    }

    nonisolated private struct Session: Decodable, Sendable {
        let meeting_key: Int?
        let date_start: String
        let date_end: String?
    }

    private struct MeetingCalendar {
        let meetings: [Meeting]
        let sessions: [Int: [Session]]
    }

    private static func meetingCalendar(season: Int, serverURL: URL) async -> MeetingCalendar {
        let rows = await archiveRows(CalendarRow.self, route: "calendar", season: season, serverURL: serverURL)
        let calendarMeetings = rows.compactMap { row -> Meeting? in
            let slots = row.sessions ?? []
            guard let name = row.name ?? row.event,
                  let start = row.date_start ?? slots.map(\.date_start).min() else { return nil }
            return Meeting(meeting_key: row.meeting_key, meeting_name: name, circuit_short_name: row.circuit,
                           location: row.location, country_name: row.country_name, date_start: start, slots: slots)
        }
        if !calendarMeetings.isEmpty { return MeetingCalendar(meetings: calendarMeetings, sessions: [:]) }
        // Older server without /v1/calendar.
        async let meetings = archiveRows(Meeting.self, route: "meetings", season: season, serverURL: serverURL)
        async let sessions = archiveRows(Session.self, route: "sessions", season: season, serverURL: serverURL)
        let (meetingRows, sessionRows) = await (meetings, sessions)
        let groupedSessions = Dictionary(grouping: sessionRows.filter { $0.meeting_key != nil }) { $0.meeting_key ?? -1 }
        return MeetingCalendar(meetings: meetingRows, sessions: groupedSessions)
    }

    private static func archiveRows<Row: Decodable & Sendable>(
        _ row: Row.Type, route: String, season: Int, serverURL: URL
    ) async -> [Row] {
        let endpoint = serverURL.appendingPathComponent("v1/" + route)
        guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return [] }
        parts.queryItems = [URLQueryItem(name: "year", value: String(season))]
        guard let url = parts.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else { return [] }
        // Meetings keep null-key rows (future GPs still carry a date); sessions need their meeting key.
        let rows = route == "sessions" ? droppingRowsWithNullKeys(data, keys: ["meeting_key"]) : data
        return (try? JSONDecoder().decode([Row].self, from: rows)) ?? []
    }

    private static func addingDates(
        to circuit: FormuliveHomeCircuit, key: Int?, calendar: MeetingCalendar
    ) -> FormuliveHomeCircuit {
        guard let meeting = matchingMeeting(for: circuit, key: key, in: calendar.meetings) else { return circuit }
        let sessions = calendar.sessions[meeting.meeting_key ?? -1] ?? meeting.slots
        var dated = circuit
        dated.startsAt = sessions.compactMap { archiveDate($0.date_start) }.min() ?? archiveDate(meeting.date_start)
        dated.endsAt = sessions.compactMap { archiveDate($0.date_end ?? $0.date_start) }.max()
        if let name = meeting.country_name {
            dated.countryCode = countryCode(for: name) ?? dated.countryCode
        }
        return dated
    }

    private static func countryCode(for name: String) -> String? {
        let key = calendarKey(name)
        let aliases = ["greatbritain": "GB", "unitedkingdom": "GB", "uk": "GB",
                       "unitedstatesofamerica": "US", "usa": "US", "uae": "AE",
                       "austin": "US", "mexicocity": "MX", "mexican": "MX",
                       "china": "CN", "chinese": "CN", "shanghai": "CN",
                       "mainlandchina": "CN", "chinamainland": "CN", "peoplesrepublicofchina": "CN"]
        if let code = aliases[key] { return code }
        let locale = Locale(identifier: "en_US_POSIX")
        return Locale.Region.isoRegions.first {
            calendarKey(locale.localizedString(forRegionCode: $0.identifier) ?? "") == key
        }?.identifier
    }

    private static func archiveDate(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
            ?? (try? Date.ISO8601FormatStyle().year().month().day().parse(value))
    }

    private static func chronological(_ circuits: [FormuliveHomeCircuit]) -> [FormuliveHomeCircuit] {
        circuits.enumerated().sorted {
            let left = $0.element.startsAt ?? .distantFuture
            let right = $1.element.startsAt ?? .distantFuture
            return left == right ? $0.offset < $1.offset : left < right
        }.map { $0.element }
    }

    private static func matchingMeeting(for circuit: FormuliveHomeCircuit, key: Int?, in meetings: [Meeting]) -> Meeting? {
        if let key, let match = meetings.first(where: { $0.meeting_key == key }) {
            return match
        }
        let title = calendarKey(circuit.title)
        let venue = calendarKey(circuit.subtitle)
        return meetings.first {
            calendarKey($0.meeting_name) == title ||
            (!venue.isEmpty && [calendarKey($0.circuit_short_name ?? ""), calendarKey($0.location ?? "")].contains(venue))
        }
    }

    private static func calendarKey(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "grand prix", with: "")
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func loadDocumentCircuits(
        season: Int, serverURL: URL
    ) async throws -> [FormuliveHomeCircuit] {
        let endpoint = serverURL.appendingPathComponent("v1/fia/documents")
        guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        parts.queryItems = [URLQueryItem(name: "year", value: String(season))]
        guard let url = parts.url else { throw URLError(.badURL) }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw CatalogError.http(http.statusCode) }
        let circuits = try JSONDecoder().decode(HomeFIADecisions.SeasonManifest.self, from: data).circuits.map { folder in
            let title = titleFromFolder(folder)
            return FormuliveHomeCircuit(id: folder, title: title, subtitle: "",
                                        shortCode: String(title.prefix(3)).uppercased(), points: [],
                                        fiaDocumentFolder: folder)
        }
        let calendar = await meetingCalendar(season: season, serverURL: serverURL)
        return chronological(circuits.map { addingDates(to: $0, key: nil, calendar: calendar) })
    }

    private static func titleFromFolder(_ folder: String) -> String {
        folder.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private static func string(_ object: [String: Any], _ keys: String...) -> String? {
        for key in keys {
            if let value = object[key] as? String, !value.isEmpty { return value }
            if let value = object[key] as? Int { return String(value) }
        }
        return nil
    }

    private static func splinePoints(_ value: Any?) -> [CGPoint] {
        guard let object = value as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: object),
              let spline = try? JSONDecoder().decode(CircuitSpline.self, from: data),
              (1...8).contains(spline.degree),
              spline.controlX.count == spline.controlY.count,
              spline.controlX.count > spline.degree,
              spline.knots.count == spline.controlX.count + spline.degree + 1,
              spline.knots[spline.degree] < spline.knots[spline.controlX.count] else {
            return []
        }
        return BSplineEvaluator.sample(spline: spline, samples: 360)
    }

    private static func points(_ value: Any?) -> [CGPoint] {
        let samples: [Any]
        if let list = value as? [Any] {
            samples = list
        } else if let geometry = value as? [String: Any],
                  let list = (geometry["points"] ?? geometry["coordinates"]) as? [Any] {
            samples = list
        } else {
            return []
        }
        return samples.compactMap { sample in
            if let pair = sample as? [Double], pair.count >= 2 {
                return CGPoint(x: pair[0], y: pair[1])
            }
            if let point = sample as? [String: Double],
               let x = point["x"], let y = point["y"] {
                return CGPoint(x: x, y: y)
            }
            return nil
        }
    }

    private enum CatalogError: LocalizedError {
        case http(Int)
        var errorDescription: String? {
            switch self {
            case .http(let status): return "Le serveur FIA a répondu avec le statut HTTP \(status)."
            }
        }
    }
}
