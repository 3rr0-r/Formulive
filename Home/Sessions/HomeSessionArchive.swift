import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

nonisolated enum HomeSessionArchive {
    struct Meeting: Decodable, Sendable {
        let meetingKey: Int
        let meetingName: String
        let circuitShortName: String?
        let location: String?
    }

    struct Session: Decodable, Sendable {
        let meetingKey: Int
        let sessionKey: Int
        let sessionName: String
        let dateStart: String
        let dateEnd: String?
        let circuitKey: Int?
        let circuitShortName: String?
        let location: String?
        let countryName: String?
        let year: Int?

        var filter: HomeFIADecisions.Session {
            HomeFIADecisions.Session.resolve(sessionName, filename: "")
        }

        var usesFinishOrder: Bool { filter == .race || filter == .sprint }
        var isQualifying: Bool { filter == .qualifying || filter == .sprintQualifying }
        var supportsPositionHistory: Bool { usesFinishOrder || filter == .qualifying || filter == .sprintQualifying }

        var isPractice: Bool {
            filter == .practice1 || filter == .practice2 || filter == .practice3
        }
    }

    struct Driver: Decodable, Sendable {
        let driverNumber: Int
        let fullName: String?
        let nameAcronym: String?
        let teamColour: String?
        let teamName: String?
    }

    struct Lap: Decodable, Sendable {
        let driverNumber: Int
        let lapNumber: Int
        let dateStart: String?
        let lapDuration: Double?
        let durationSector1: Double?
        let durationSector2: Double?
        let durationSector3: Double?
        let isPitOutLap: Bool?
        let isPitInLap: Bool?
        let isDeleted: Bool?
    }

    struct Position: Decodable, Sendable {
        let driverNumber: Int
        let position: Int
        let date: String
    }

    struct Control: Decodable, Sendable {
        let driverNumber: Int?
        let message: String
        let category: String?
        let status: String?
        let date: String?
        let flag: String?
        let scope: String?
        let sector: Int?
    }

    struct Row: Identifiable, Sendable {
        let id: Int
        let name: String
        let code: String
        let teamColour: String?
        let position: Int?
        let best: Lap?
        let completedLaps: Int
        let timedLaps: Int
        let medianLap: Double?
        let teamName: String?
        /// Gomme montée sur le meilleur tour (SOFT, MEDIUM, HARD, INTERMEDIATE, WET), si connue.
        var compound: String? = nil
    }

    static func date(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    static func timestamp(_ value: Date) -> String {
        Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(value)
    }

    static func lapSeconds(_ value: String) -> Double? {
        let parts = value.split(separator: ":")
        guard parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]) else { return nil }
        return minutes * 60 + seconds
    }

    static func formatted(_ value: Double) -> String {
        let milliseconds = Int((max(0, value) * 1000).rounded())
        return String(format: "%d:%02d.%03d", milliseconds / 60000, milliseconds / 1000 % 60, milliseconds % 1000)
    }

    static func capture(_ pattern: String, _ value: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let range = Range(match.range(at: 1), in: value) else { return nil }
        return String(value[range])
    }

    static func sessionQuery(_ session: Session) -> [URLQueryItem] {
        [URLQueryItem(name: "session_key", value: String(session.sessionKey))]
    }

    static func optional<Value: Decodable & Sendable>(
        _ type: Value.Type, _ route: String, _ server: URL, _ query: [URLQueryItem]
    ) async -> Value? {
        try? await fetch(type, route, server, query)
    }

    static func fetch<Value: Decodable & Sendable>(
        _ type: Value.Type, _ route: String, _ server: URL, _ query: [URLQueryItem]
    ) async throws -> Value {
        var parts = URLComponents(url: server.appendingPathComponent("v1/" + route), resolvingAgainstBaseURL: false)
        parts?.queryItems = query
        guard let url = parts?.url else { throw URLError(.badURL) }
        for attempt in 0..<5 {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 202 && attempt < 4 {
                let retry = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 1
                try await Task.sleep(for: .seconds(min(4, max(0.5, retry))))
                continue
            }
            guard http.statusCode == 200 else { throw URLError(.resourceUnavailable) }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let rows = (route == "sessions" || route == "meetings")
                ? droppingRowsWithNullKeys(data, keys: route == "meetings" ? ["meeting_key", "meeting_name"] : ["session_key", "meeting_key"])
                : data
            return try decoder.decode(type, from: rows)
        }
        throw URLError(.resourceUnavailable)
    }
}
