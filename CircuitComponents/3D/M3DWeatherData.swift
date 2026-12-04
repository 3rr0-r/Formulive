import Foundation
import Observation
import simd

nonisolated enum M3DWeatherLayer: String, CaseIterable, Identifiable {
    case none, temperature, wind, precipitation
    var id: String { rawValue }
    var title: String {
        let key: String
        switch self {
        case .none: key = "None"
        case .temperature: key = "Temperature"
        case .wind: key = "Wind"
        case .precipitation: key = "Precipitation"
        }
        return M3DWeatherText.text(key)
    }
    var symbol: String {
        switch self {
        case .none: return "square.slash"
        case .temperature: return "thermometer.medium"
        case .wind: return "wind"
        case .precipitation: return "cloud.rain.fill"
        }
    }
}

nonisolated enum M3DWeatherText {
    static func text(_ key: String) -> String {
        let language = CircuitL10n.language
        let preferences = language == "system" ? Locale.preferredLanguages : [language]
        let preferred = Bundle.preferredLocalizations(from: Bundle.main.localizations, forPreferences: preferences).first
        let bundle = preferred.flatMap { Bundle.main.path(forResource: $0, ofType: "lproj") }
            .flatMap(Bundle.init(path:)) ?? .main
        return bundle.localizedString(forKey: key, value: key, table: "Localizable")
    }
}

nonisolated struct M3DWeatherField: Decodable, Sendable {
    struct Node: Decodable, Sendable {
        let temperature: [Float?]
        let rain: [Float?]
        let u: [Float?]
        let v: [Float?]
    }
    let schema: Int
    let origin: [Double]
    let radius_m: Float
    let columns: Int
    let rows: Int
    let times: [Double]
    let samples: [Node]
    let generated_at: Double
    let source: String
    let product: String
    let native_cells: Int
    let stale: Bool
    var id: String { "\(origin)|\(radius_m)|\(times.first ?? 0)|\(generated_at)" }

    func validate() throws -> Self {
        guard schema == 1, columns == 5, rows == 5, samples.count == 25,
              origin.count == 2, origin.allSatisfy(\.isFinite),
              (-180...180).contains(origin[0]), (-85...85).contains(origin[1]),
              radius_m.isFinite, (1000...100000).contains(radius_m),
              (2...96).contains(times.count), times.allSatisfy(\.isFinite), generated_at.isFinite,
              zip(times,times.dropFirst()).allSatisfy({ $0.1-$0.0 == 3600 }) else {
            throw URLError(.cannotParseResponse)
        }
        for node in samples {
            for array in [node.temperature,node.rain,node.u,node.v] {
                guard array.count == times.count, array.allSatisfy({ $0?.isFinite ?? true }) else {
                    throw URLError(.cannotParseResponse)
                }
            }
        }
        return self
    }
    func contains(_ date: Date) -> Bool {
        guard let first = times.first, let last = times.last else { return false }
        return (first...last).contains(date.timeIntervalSince1970)
    }
    func frame(at date: Date) -> M3DWeatherFrame? {
        guard contains(date) else { return nil }
        let instant = date.timeIntervalSince1970
        let a = min(times.count-2,max(0,Int((instant-times[0])/3600)))
        let b = a+1, fraction = Float((instant-times[a])/3600)
        func interpolate(_ values: [Float?]) -> Float? {
            if fraction <= 0 { return values[a] }
            if fraction >= 1 { return values[b] }
            guard let first = values[a], let last = values[b] else { return nil }
            return first+(last-first)*fraction
        }
        let nodes = samples.map { node -> M3DWeatherFrame.Value in
            let u = interpolate(node.u), v = interpolate(node.v)
            // Open-Meteo precipitation is the preceding hour's AMOUNT. Do not
            // interpolate accumulations into invented moving radar echoes.
            return .init(temperature: interpolate(node.temperature),
                rain: node.rain[fraction <= 0 ? a : b],
                wind: u.flatMap { x in v.map { SIMD2<Float>(x,$0) } })
        }
        return M3DWeatherFrame(radius: radius_m,columns: columns,rows: rows,values: nodes)
    }
}

nonisolated struct M3DWeatherFrame: Sendable {
    struct Value: Sendable {
        let temperature: Float?
        let rain: Float?
        let wind: SIMD2<Float>?
        func scalar(_ layer: M3DWeatherLayer) -> Float? {
            switch layer {
            case .none: return nil
            case .temperature: return temperature
            case .precipitation: return rain
            case .wind: return wind.map { simd_length($0)*3.6 }
            }
        }
    }
    let radius: Float
    let columns: Int
    let rows: Int
    let values: [Value]

    func sample(east: Float,north: Float) -> Value {
        let missing = Value(temperature: nil,rain: nil,wind: nil)
        guard abs(east)<=radius, abs(north)<=radius else { return missing }
        let x = min(Float(columns-1)-0.00001,max(0,(east/radius+1)*Float(columns-1)/2))
        let y = min(Float(rows-1)-0.00001,max(0,(north/radius+1)*Float(rows-1)/2))
        let c = Int(x), r = Int(y), fx = x-Float(c), fy = y-Float(r)
        let indices = [r*columns+c,r*columns+c+1,(r+1)*columns+c,(r+1)*columns+c+1]
        let weights: [Float] = [(1-fx)*(1-fy),fx*(1-fy),(1-fx)*fy,fx*fy]
        func scalar(_ key: (Value)->Float?) -> Float? {
            var result: Float = 0
            for (index,weight) in zip(indices,weights) where weight>0.000001 {
                guard let value = key(values[index]) else { return nil }
                result += value*weight
            }
            return result
        }
        let u = scalar { $0.wind?.x }, v = scalar { $0.wind?.y }
        return Value(temperature: scalar { $0.temperature }, rain: scalar { $0.rain },
                     wind: u.flatMap { x in v.map { SIMD2<Float>(x,$0) } })
    }
}

@MainActor @Observable
final class M3DWeatherState {
    var layer: M3DWeatherLayer = .none
    var opacity: Double = 0.42
    private(set) var field: M3DWeatherField?
    private(set) var loading = false
    private(set) var error: String?
    var retry = 0
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var identity = ""
    @ObservationIgnored private var loadedAt = Date.distantPast

    func load(location: M3DSolarLocation,date: Date,radius: Float) async {
        let token = UUID(); generation = token
        let key = "\(AppServerConfig.dataServerBaseURL)|\(location.longitude)|\(location.latitude)|\(radius)"
        if identity != key { field = nil; identity = key }
        if let field, field.contains(date), Date().timeIntervalSince(loadedAt)<900 {
            loading = false; error = nil; return
        }
        loading = true; error = nil
        defer { if generation == token { loading = false } }
        do {
            let value = try await M3DWeatherHTTP.shared.load(location: location,date: date,radius: radius)
            try Task.checkCancellation()
            guard generation == token else { return }
            field = value; loadedAt = Date()
        } catch is CancellationError {} catch {
            guard generation == token, !Task.isCancelled else { return }
            self.error = M3DWeatherText.text("Weather unavailable. Check the weather server.")
        }
    }
    func requestRetry() { loadedAt = .distantPast; retry += 1 }
    func reset() { generation = UUID(); field = nil; loading = false; error = nil; identity = "" }
}

actor M3DWeatherHTTP {
    static let shared = M3DWeatherHTTP()
    private let session = URLSession(configuration: .serverEphemeral)
    nonisolated static func dayKey(_ date: Date) -> String {
        let calendar = M3DSolarClock.utcCalendar
        let parts = calendar.dateComponents([.year,.month,.day],from: date)
        return String(format: "%04d-%02d-%02d",parts.year!,parts.month!,parts.day!)
    }
    func load(location: M3DSolarLocation,date: Date,radius: Float) async throws -> M3DWeatherField {
        let base = AppServerConfig.dataServerBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var url = URLComponents(string: base+"/v1/weather/field") else { throw URLError(.badURL) }
        url.queryItems = [URLQueryItem(name: "latitude",value: String(location.latitude)),
                         URLQueryItem(name: "longitude",value: String(location.longitude)),
                         URLQueryItem(name: "radius_m",value: String(Int(radius.rounded()))),
                         URLQueryItem(name: "date",value: Self.dayKey(date))]
        guard let target = url.url else { throw URLError(.badURL) }
        var request = URLRequest(url: target); request.timeoutInterval = 55
        let (bytes,response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              bytes.count<4*1024*1024 else { throw URLError(.badServerResponse) }
        let field = try JSONDecoder().decode(M3DWeatherField.self,from: bytes).validate()
        guard abs(field.origin[0]-location.longitude)<0.00001,
              abs(field.origin[1]-location.latitude)<0.00001,
              abs(field.radius_m-radius)<2, field.contains(date) else { throw URLError(.cannotParseResponse) }
        return field
    }

}
