import Foundation

// MARK: - DRS

enum DRSState: String, Codable {
    case off = "DRS OFF"
    case detected = "DRS DETECTED"
    case on = "DRS ON"
    case unknown = "DRS UNKNOWN"

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()

        if container.decodeNil() {
            self = .unknown
            return
        }

        let value = try container.decode(Int.self)

        switch value {
        case 0, 1:
            self = .off

        case 8:
            self = .detected

        case 10, 12, 14:
            self = .on

        default:
            self = .unknown
        }
    }
}


// MARK: - Car Data

struct CarData: Codable, Identifiable {

    let date: String
    let sessionKey: Int
    let speed: Int
    let drs: DRSState
    let rpm: Int
    let brake: Int
    let driverNumber: Int
    let throttle: Int
    let meetingKey: Int
    let nGear: Int

    var id: String {
        "\(date)-\(driverNumber)"
    }

    enum CodingKeys: String, CodingKey {
        case date
        case sessionKey = "session_key"
        case speed
        case drs
        case rpm
        case brake
        case driverNumber = "driver_number"
        case throttle
        case meetingKey = "meeting_key"
        case nGear = "n_gear"
    }
}


// MARK: - Session

struct Session: Codable, Identifiable {

    let circuitKey: Int
    let circuitShortName: String

    let countryName: String

    private let rawDateStart: String

    let dateEnd: String

    let location: String

    let meetingKey: Int
    let sessionKey: Int

    let sessionName: String
    let sessionType: String

    let year: Int


    // MARK: - Identifiable

    var id: Int {
        sessionKey
    }


    /// Code CIO (AUS, KSA, BRN…) déduit du nom de pays : le serveur ne publie pas `country_code`.
    var countryCode: String { Self.cioCodes[countryName] ?? "" }

    /// shortcut: le serveur ne publie aucune séance annulée ; à brancher si API.md ajoute un champ.
    var isCancelled: Bool { false }

    static let cioCodes = [
        "Australia": "AUS", "Austria": "AUT", "Azerbaijan": "AZE", "Bahrain": "BRN", "Belgium": "BEL", "Brazil": "BRA",
        "Canada": "CAN", "China": "CHN", "France": "FRA", "Germany": "GER", "Hungary": "HUN", "Italy": "ITA", "Japan": "JPN",
        "Malaysia": "MAS", "Mexico": "MEX", "Monaco": "MON", "Netherlands": "NED", "Portugal": "POR", "Qatar": "QAT",
        "Saudi Arabia": "KSA", "Singapore": "SGP", "Spain": "ESP", "United Arab Emirates": "UAE", "United Kingdom": "GBR",
        "United States": "USA",
    ]

    // MARK: - Date

    var dateStart: Date {
        if let date = AppISO8601.parse(rawDateStart) { return date }
        appLog("❌ Impossible de convertir date_start : \(rawDateStart)")
        return Date()
    }


    // MARK: - Coding Keys

    enum CodingKeys: String, CodingKey {

        case circuitKey = "circuit_key"
        case circuitShortName = "circuit_short_name"

        case countryName = "country_name"

        case rawDateStart = "date_start"

        case dateEnd = "date_end"

        case location

        case meetingKey = "meeting_key"
        case sessionKey = "session_key"

        case sessionName = "session_name"
        case sessionType = "session_type"

        case year
    }
}


// MARK: - Circuit

// MARK: - Circuit

struct Circuit: Identifiable {

    let circuitKey: Int
    let name: String
    let country: String
    let countryCode: String
    let sessions: [Session]

    var id: Int {
        circuitKey
    }

    // MARK: - Country Flag

    var flag: String {

        let countryCodes: [String: String] = [
            "BHR": "BH",
            "BRA": "BR",
            "JPN": "JP",
            "CHN": "CN",
            "AUS": "AU",
            "GBR": "GB",
            "ITA": "IT",
            "ESP": "ES",
            "CAN": "CA",
            "AUT": "AT",
            "BEL": "BE",
            "HUN": "HU",
            "NLD": "NL",
            "AZE": "AZ",
            "SGP": "SG",
            "USA": "US",
            "MEX": "MX",
            "QAT": "QA",
            "ARE": "AE",
            "SAU": "SA",
            "MON": "MC"
        ]

        guard let alpha2 = countryCodes[countryCode.uppercased()] else {
            return "🏁"
        }

        return alpha2
            .unicodeScalars
            .map {
                String(UnicodeScalar(127397 + $0.value)!)
            }
            .joined()
    }
}

struct StartingGrid: Codable, Identifiable {

    let position: Int
    let driverNumber: Int
    let lapDuration: Double?
    let meetingKey: Int
    let sessionKey: Int

    var id: Int {
        driverNumber
    }

    enum CodingKeys: String, CodingKey {
        case position
        case driverNumber = "driver_number"
        case lapDuration = "lap_duration"
        case meetingKey = "meeting_key"
        case sessionKey = "session_key"
    }
}

struct Driver: Codable, Identifiable {

    let driverNumber: Int
    let fullName: String
    let teamName: String
    let teamColour: String

    var id: Int {
        driverNumber
    }

    enum CodingKeys: String, CodingKey {
        case driverNumber = "driver_number"
        case fullName = "full_name"
        case teamName = "team_name"
        case teamColour = "team_colour"
    }
}

