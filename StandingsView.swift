import SwiftUI

/// Classements pilotes / écuries d'une saison, d'après le dernier Grand Prix couru (serveur d'archives).
struct StandingsView: View {
    let year: Int

    private struct Row: Identifiable {
        let id: String
        let position: Int
        let name: String
        let detail: String?
        let colour: Color
        let points: Double
    }

    private struct DriverPoints: Decodable {
        let driverNumber: Int
        let positionCurrent: Int?
        let pointsCurrent: Double?
        enum CodingKeys: String, CodingKey {
            case driverNumber = "driver_number", positionCurrent = "position_current", pointsCurrent = "points_current"
        }
    }

    private struct TeamPoints: Decodable {
        let teamName: String
        let positionCurrent: Int?
        let pointsCurrent: Double?
        enum CodingKeys: String, CodingKey {
            case teamName = "team_name", positionCurrent = "position_current", pointsCurrent = "points_current"
        }
    }

    @State private var showsTeams = false
    @State private var drivers: [Row] = []
    @State private var teams: [Row] = []
    @State private var isLoading = true
    @State private var failed = false

    var body: some View {
        VStack(spacing: 12) {
            Picker("Classement", selection: $showsTeams) {
                Text("Pilotes").tag(false)
                Text("Écuries").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)

            let rows = showsTeams ? teams : drivers
            if isLoading {
                ProgressView().frame(maxHeight: .infinity)
            } else if rows.isEmpty {
                Text(failed ? "Données indisponibles. Vérifiez la connexion." : "Aucun classement pour \(String(year)).")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding(32)
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(rows) { row in
                            HStack(spacing: 12) {
                                Text(verbatim: "\(row.position)")
                                    .font(.headline.monospacedDigit()).frame(width: 28)
                                RoundedRectangle(cornerRadius: 2).fill(row.colour).frame(width: 4, height: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.name).font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                    if let detail = row.detail {
                                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 8)
                                Text(row.points.formatted(.number.precision(.fractionLength(0...1))))
                                    .font(.headline.monospacedDigit())
                            }
                            .padding(12)
                            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 24)
                }
            }
        }
        .padding(.top, 8)
        .background(Color.black.ignoresSafeArea())
        .navigationTitle("Classements \(String(year))")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: year) { await load() }
    }

    private func load() async {
        isLoading = true; failed = false
        defer { isLoading = false }
        do {
            let races = try await get(Session.self, .sessions, ["year": String(year), "session_name": "Race"])
            guard let last = races.filter({ $0.dateStart <= Date() }).max(by: { $0.dateStart < $1.dateStart }) else {
                drivers = []; teams = []; return
            }
            let key = ["session_key": String(last.sessionKey)]
            // Séquentiel : le serveur répond 429 en cas de requêtes parallèles trop nombreuses.
            let p = try await get(DriverPoints.self, .championshipDrivers, key)
            let t = try await get(TeamPoints.self, .championshipTeams, key)
            let r = try await get(Driver.self, .drivers, key)
            let byNumber = Dictionary(r.map { ($0.driverNumber, $0) }, uniquingKeysWith: { a, _ in a })
            let colourByTeam = Dictionary(r.map { ($0.teamName, Self.colour($0.teamColour)) }, uniquingKeysWith: { a, _ in a })
            drivers = p.compactMap { item in
                guard let position = item.positionCurrent, let points = item.pointsCurrent,
                      let driver = byNumber[item.driverNumber] else { return nil }
                return Row(id: "d\(item.driverNumber)", position: position, name: driver.fullName.capitalized,
                           detail: driver.teamName, colour: Self.colour(driver.teamColour), points: points)
            }.sorted { $0.position < $1.position }
            teams = t.compactMap { item in
                guard let position = item.positionCurrent, let points = item.pointsCurrent else { return nil }
                return Row(id: "t\(item.teamName)", position: position, name: item.teamName, detail: nil,
                           colour: colourByTeam[item.teamName] ?? .gray, points: points)
            }.sorted { $0.position < $1.position }
        } catch {
            failed = !(error is CancellationError)
            drivers = []; teams = []
        }
    }

    private func get<T: Decodable>(_ type: T.Type, _ endpoint: LiveTimingEndpoint,
                                   _ filters: [String: String]) async throws -> [T] {
        do { return try await LiveTimingAPI.fetch(type, endpoint: endpoint, filters: filters) }
        catch is CancellationError { throw CancellationError() }
        catch {
            try await Task.sleep(for: .seconds(1))
            return try await LiveTimingAPI.fetch(type, endpoint: endpoint, filters: filters)
        }
    }

    private static func colour(_ hex: String) -> Color {
        guard let value = UInt32(hex, radix: 16), hex.count == 6 else { return .gray }
        return Color(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255,
                     blue: Double(value & 255) / 255)
    }
}
