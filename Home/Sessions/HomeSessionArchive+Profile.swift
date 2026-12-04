//
//  HomeSessionArchive+Profile.swift
//  Séances récentes, télémétrie et pilotes du profil.
//

import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

nonisolated extension HomeSessionArchive {
    static func recentDriverSessions(year: Int, serverURL: URL) async throws -> [Session] {
        let query = [URLQueryItem(name: "year", value: String(year))]
        let sessions = try await fetch([Session].self, "sessions", serverURL, query)
        return Array(sessions.filter { session in
            session.filter != .unspecified && (date(session.dateStart).map { $0 <= .now } ?? false)
        }.sorted { $0.dateStart > $1.dateStart }.prefix(5))
    }

    struct ProfileTelemetry: Sendable {
        let sessionKey: Int
        let date: String
        let label: String
        let stop: Double?
        let stops: [Double]
        let best: Double?
        let median: Double?
    }

    struct ProfilePitReport: Decodable, Sendable {
        let driverNumber: Int
        let lapNumber: Int?
        let stopDuration: Double?
    }

    @concurrent static func profileTelemetry(year: Int, driver: HomeDriverArchive.Driver,
                                             events: [HomeDriverArchive.GrandPrix], serverURL: URL) async -> [ProfileTelemetry] {
        let query = [URLQueryItem(name: "year", value: String(year))]
        guard let calendar = try? await fetch([Session].self, "sessions", serverURL, query) else { return [] }
        let races = calendar.filter { session in
            session.filter == .race && session.dateEnd.flatMap(date).map { $0 <= .now } == true
        }.sorted { $0.dateStart < $1.dateStart }
        var samples: [ProfileTelemetry] = []
        let names = Set([driver.name, driver.fullName].map(HomeDriverArchive.nameKey))
        let calendarEvents = events.filter { $0.year == year }
        for session in races {
            if Task.isCancelled { return [] }
            let date = String(session.dateStart.prefix(10))
            let flag = calendarEvents.first { $0.date == date }?.flag ?? session.countryName.flatMap { country in
                Locale.Region.isoRegions.first(where: {
                    Locale(identifier: "en_US").localizedString(forRegionCode: $0.identifier)?
                        .caseInsensitiveCompare(country) == .orderedSame
                }).map {
                    $0.identifier.unicodeScalars.compactMap { UnicodeScalar($0.value + 127397) }.map { String($0) }.joined()
                }
            }
            guard let roster = try? await driverRoster(for: session, serverURL: serverURL),
                  let car = roster.first(where: {
                      $0.fullName.map { names.contains(HomeDriverArchive.nameKey($0)) } == true
                          || (driver.abbreviation != nil && $0.nameAcronym == driver.abbreviation)
                  }) else { continue }
            let query = sessionQuery(session) + [URLQueryItem(name: "driver_number", value: String(car.driverNumber))]
            async let lapRows = optional([Lap].self, "laps", serverURL, query)
            async let reports = optional([ProfilePitReport].self, "pit_detail", serverURL,
                                         query + [URLQueryItem(name: "kind", value: "report")])
            let (laps, pitReports) = await (lapRows, reports)
            let times = (laps ?? []).compactMap { lap -> Double? in
                guard lap.driverNumber == car.driverNumber, lap.isPitOutLap != true, lap.isPitInLap != true,
                      lap.isDeleted != true, let time = lap.lapDuration, time.isFinite, time > 0 else { return nil }
                return time
            }.sorted()
            let median: Double? = times.isEmpty ? nil : (times[times.count / 2] + times[(times.count - 1) / 2]) / 2
            let stops = (pitReports ?? []).filter { $0.driverNumber == car.driverNumber }
            let byLap = Dictionary(grouping: stops, by: \.lapNumber)
            let durations = byLap.values.compactMap { rows in
                rows.compactMap(\.stopDuration).last { $0.isFinite && $0 > 0 }
            }.sorted()
            samples.append(ProfileTelemetry(sessionKey: session.sessionKey, date: session.dateStart, label: flag ?? "🏁",
                                            stop: durations.first, stops: durations,
                                            best: times.first, median: median))
        }
        return samples
    }

    static func latestDriverRace(year: Int, serverURL: URL) async throws -> (session: Session, meeting: Meeting)? {
        let query = [URLQueryItem(name: "year", value: String(year))]
        async let sessionRows = fetch([Session].self, "sessions", serverURL, query)
        async let meetingRows = fetch([Meeting].self, "meetings", serverURL, query)
        let (sessions, meetings) = try await (sessionRows, meetingRows)
        guard let session = sessions.filter({ row in
            row.filter == .race && (row.dateEnd.flatMap(date).map { $0 <= .now } ?? false)
        }).max(by: { $0.dateStart < $1.dateStart }),
              let meeting = meetings.first(where: { $0.meetingKey == session.meetingKey }) else { return nil }
        return (session, meeting)
    }

    static func driverRoster(for session: Session, serverURL: URL) async throws -> [Driver] {
        try await fetch([Driver].self, "drivers", serverURL, sessionQuery(session))
    }
}
