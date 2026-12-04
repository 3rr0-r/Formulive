import SwiftUI
import Foundation
import Charts
import Combine

nonisolated struct CircuitSessionWeatherWire: Decodable, Sendable {
    let kind: String
    let date: String
    let label: String?
    let air_temperature: Double?
    let track_temperature: Double?
    let wind_speed: Double?
    let wind_direction: Double?
    let rainfall: Double?
}

nonisolated struct CircuitWeatherObservation: Identifiable, Sendable {
    let date: Date
    let air: Double?
    let track: Double?
    let wind: Double? // LiveTiming: m/s. Conversion to km/h is display-only.
    let direction: Double? // Meteorological bearing: direction wind comes FROM.
    let rain: Double? // Binary indicator; never present as a measured amount.
    var id: Date { date }
}

nonisolated struct CircuitWeatherBoundary: Identifiable, Sendable {
    let date: Date
    let label: String
    var id: String { "\(date.timeIntervalSince1970)|\(label)" }
}

nonisolated struct CircuitSessionPrecipitation: Decodable, Sendable {
    struct Sample: Decodable, Sendable {
        let time: Double
        let amount: Double
    }
    let source: String
    let stale: Bool
    let interval_seconds: Int?
    let samples: [Sample]
}

@MainActor final class CircuitSessionWeatherStore: ObservableObject {
    @Published private(set) var observations: [CircuitWeatherObservation] = []
    @Published private(set) var boundaries: [CircuitWeatherBoundary] = []
    @Published var unavailable = false
    @Published private(set) var precipitation: [CircuitSessionPrecipitation.Sample] = []
    @Published private(set) var precipitationStale = false
    @Published private(set) var precipitationInterval = 3600
    private var identity = ""
    func configure(_ value: String) {
        guard identity != value else { return }
        identity = value; observations = []; boundaries = []; unavailable = false
        precipitation = []; precipitationStale = false
        precipitationInterval = 3600
    }
    func ingestPrecipitation(_ result: CircuitSessionPrecipitation) {
        precipitation = result.samples.filter { $0.time.isFinite && $0.amount.isFinite && $0.amount >= 0 }
            .sorted { $0.time < $1.time }
        precipitationStale = result.stale
        precipitationInterval = result.interval_seconds == 900 ? 900 : 3600
    }
    func precipitationAmount(at date: Date) -> Double? {
        guard let last = precipitation.last(where: { $0.time <= date.timeIntervalSince1970 }),
              date.timeIntervalSince1970 - last.time < Double(precipitationInterval) else { return nil }
        return last.amount
    }
    func ingest(_ rows: [CircuitSessionWeatherWire]) {
        var samples: [Date: CircuitWeatherObservation] = [:]
        var marks: [String: CircuitWeatherBoundary] = [:]
        for row in rows {
            guard let date = AppISO8601.parse(row.date) else { continue }
            if row.kind == "marker", let label = row.label {
                let mark = CircuitWeatherBoundary(date: date, label: label)
                marks[mark.id] = mark
            } else if row.kind == "weather" {
                samples[date] = .init(date: date, air: row.air_temperature, track: row.track_temperature,
                    wind: row.wind_speed, direction: row.wind_direction, rain: row.rainfall)
            }
        }
        observations = samples.values.sorted { $0.date < $1.date }
        boundaries = marks.values.sorted { $0.date < $1.date }
        unavailable = observations.isEmpty
    }
    func current(at date: Date) -> CircuitWeatherObservation? {
        // Hold the last actual observation. Never interpolate with future weather.
        var low = 0, high = observations.count
        while low < high {
            let middle = (low + high) / 2
            if observations[middle].date <= date { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? observations[low - 1] : nil
    }
}

extension CircuitView {
    func runSessionPrecipitationFeed() async {
        let identity = "\(selectedCircuitSessionKey ?? -1)|\(String(describing: playbackRequestScope?.id))"
        sessionWeather.configure(identity)
        guard isCircuitPageVisible, scenePhase != .background, !isCircuitTransitioning,
              let session = selectedCircuitSession, let scope = playbackRequestScope,
              let circuit = displayedCircuit ?? selectedCircuit, let start = session.startDate else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        while !Task.isCancelled {
            do {
                let base = AppServerConfig.dataServerBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                guard var components = URLComponents(string: base + "/v1/weather/circuit") else { return }
                components.queryItems = [URLQueryItem(name: "year", value: String(circuit.metadata.year)),
                    URLQueryItem(name: "circuit", value: circuit.metadata.circuit),
                    URLQueryItem(name: "date", value: formatter.string(from: start))]
                guard let url = components.url else { return }
                var request = URLRequest(url: url)
                request.timeoutInterval = 95
                let (data, response) = try await scope.network.data(for: request)
                try Task.checkCancellation()
                guard selectedCircuitSessionKey == session.id, playbackRequestScope?.id == scope.id else { return }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let result = try JSONDecoder().decode(CircuitSessionPrecipitation.self, from: data)
                sessionWeather.ingestPrecipitation(result)
                if !selectedSessionIsLive && !result.stale { return }
            } catch {
                if Task.isCancelled { return }
                if CIRCUIT_DEBUG_PERFORMANCE_LOGS { appLog("[CircuitRain] session=\(session.id): \(error)") }
            }
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
        }
    }

    func runSessionWeatherFeed() async {
        let identity = "\(selectedCircuitSessionKey ?? -1)|\(String(describing: playbackRequestScope?.id))"
        sessionWeather.configure(identity)
        guard isCircuitPageVisible, scenePhase != .background, !isCircuitTransitioning,
              let session = selectedCircuitSession, let scope = playbackRequestScope,
              liveStatus?.session != session.id else { return } // en direct : alimenté par le flux
        // Session non live : la relance ne concerne que les échecs ou un
        // serveur sans données. Repli exponentiel 5 s → 60 s au lieu d'un
        // martèlement fixe toutes les 5 s. Une réponse exploitable le remet à 5 s.
        var retryDelay: Double = 5
        while !Task.isCancelled {
            do {
                let url = try CircuitLocalURL.make(base: CircuitLiveTimingConfig.baseURL, endpoint: "weather",
                    filters: [URLQueryItem(name: "session_key", value: String(session.id))])
                let rows = try await CircuitLocalHTTP.shared.archivePitDetails([CircuitSessionWeatherWire].self,
                    url: url, network: scope.network)
                try Task.checkCancellation()
                guard selectedCircuitSessionKey == session.id, playbackRequestScope?.id == scope.id else { return }
                if let rows {
                    sessionWeather.ingest(rows)
                    retryDelay = 5
                    if !selectedSessionIsLive { return }
                } else if sessionWeather.observations.isEmpty { sessionWeather.unavailable = true }
            } catch {
                if Task.isCancelled { return }
                if sessionWeather.observations.isEmpty { sessionWeather.unavailable = true }
                if CIRCUIT_DEBUG_PERFORMANCE_LOGS { appLog("[CircuitWeather] session=\(session.id): \(error)") }
            }
            do { try await Task.sleep(for: .seconds(selectedSessionIsLive ? 10 : retryDelay)) } catch { return }
            retryDelay = min(retryDelay * 2, 60)
        }
    }

    func sessionWeatherBubble(width: CGFloat) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let cursor = visiblePlaybackDate(at: timeline.date) ?? playbackDate
            let sample = cursor.flatMap { sessionWeather.current(at: $0) }
            Button {
                AppHaptics.shared.play(.menuOpen)
                withAnimation(.easeInOut(duration: 0.3)) { isSessionWeatherPresented = true }
            } label: {
                CircuitWeatherSummary(sample: sample, unavailable: sessionWeather.unavailable,
                    precipitation: cursor.flatMap { sessionWeather.precipitationAmount(at: $0) })
                    .frame(width: width, height: 94)
                    .background { CircuitFactsMenuGlassBackground().environment(\.circuitDuoClearGlass, true) }
                    .contentShape(RoundedRectangle(cornerRadius: 30))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Session weather")
            .accessibilityHint("Show weather charts")
        }
    }

    var sessionWeatherCharts: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            CircuitSessionWeatherCharts(observations: sessionWeather.observations,
                boundaries: sessionWeather.boundaries,
                precipitation: sessionWeather.precipitation,
                precipitationStale: sessionWeather.precipitationStale,
                precipitationInterval: sessionWeather.precipitationInterval,
                cursor: visiblePlaybackDate(at: timeline.date) ?? playbackDate ?? .distantPast,
                unavailable: sessionWeather.unavailable,
                onClose: { withAnimation(.easeInOut(duration: 0.3)) { isSessionWeatherPresented = false } })
        }
    }
}

private struct CircuitWeatherSummary: View {
    let sample: CircuitWeatherObservation?
    let unavailable: Bool
    let precipitation: Double?
    private func number(_ value: Double?, suffix: String) -> String {
        value.map { String(format: "%.1f", $0) + suffix } ?? "—"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                metric("Air", symbol: "thermometer.medium", value: number(sample?.air, suffix: "°"))
                Spacer(minLength: 0)
                metric("Track", symbol: "road.lanes", value: number(sample?.track, suffix: "°"))
            }
            HStack(spacing: 5) {
                Image(systemName: "wind")
                Text(number(sample?.wind.map { $0 * 3.6 }, suffix: " km/h"))
                if let direction = sample?.direction {
                    Image(systemName: "arrow.up").rotationEffect(.degrees(direction + 180))
                }
                Spacer(minLength: 0)
                if let precipitation, precipitation > 0 {
                    Label(String(format: "≈%.1f mm/h", precipitation), systemImage: "cloud.rain.fill")
                        .foregroundStyle(.cyan).font(.system(size: 9))
                } else if (sample?.rain ?? 0) > 0 {
                    // Preserve the local detector when the external amount is
                    // missing or its hourly estimate missed a short shower.
                    Image(systemName: "cloud.rain.fill").foregroundStyle(.cyan)
                }
            }
            .font(.system(size: 11, weight: .medium)).monospacedDigit()
            if sample == nil {
                Text(unavailable ? "Weather unavailable" : "Waiting for weather")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.white).padding(.horizontal, 13).padding(.vertical, 10)
    }
    private func metric(_ title: String, symbol: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: symbol).font(.system(size: 10)).foregroundStyle(.white.opacity(0.65))
            Text(value).font(.system(size: 19, weight: .semibold)).monospacedDigit()
        }
    }
}

// Passed only to the 2D renderer. The default leaves previews/other callers alone.
private struct CircuitSessionWeatherStoreKey: EnvironmentKey {
    static let defaultValue: CircuitSessionWeatherStore? = nil
}

extension EnvironmentValues {
    var circuitSessionWeatherStore: CircuitSessionWeatherStore? {
        get { self[CircuitSessionWeatherStoreKey.self] }
        set { self[CircuitSessionWeatherStoreKey.self] = newValue }
    }
}

// Sampled by CircuitCanvas with the map's actual presentation camera. No second
// camera approximation and no geometry preferences sent back to CircuitView.
struct CircuitSessionWindLayer: View {
    @ObservedObject var store: CircuitSessionWeatherStore
    let cursor: Date
    let camera: CGAffineTransform
    let referenceSize: CGSize
    let active: Bool
    @State private var displayedDirection: Double?
    var body: some View {
        if active, let sample = store.current(at: cursor),
           let speed = sample.wind, let direction = sample.direction, speed > 0 {
            CircuitSessionWindThreads(speed: speed, direction: displayedDirection ?? direction,
                camera: camera, referenceSize: referenceSize)
                .allowsHitTesting(false).accessibilityHidden(true)
                .onAppear { displayedDirection = direction }
                .onChange(of: direction) { _, target in
                    let current = displayedDirection ?? target
                    let remainder = (target - current).truncatingRemainder(dividingBy: 360)
                    let delta = remainder > 180 ? remainder - 360
                        : remainder < -180 ? remainder + 360 : remainder
                    // Uniform rotation over the shortest arc, including north
                    // crossings (359° -> 1° travels 2°, not 358°).
                    withAnimation(.linear(duration: 1.2)) {
                        displayedDirection = current + delta
                    }
                }
        }
    }
}

private struct CircuitSessionWindThreads: View, Animatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let speed: Double // m/s
    var direction: Double
    let camera: CGAffineTransform
    let referenceSize: CGSize

    // Only the bearing interpolates. The map camera stays on its current
    // presentation frame, so smoothing wind never delays camera tracking.
    var animatableData: Double {
        get { direction }
        set { direction = newValue }
    }

    // 18 streaks per overview viewport at 2 km/h. A fixed random threshold
    // selects fractional layers without repositioning existing streaks.
    private var density: Double { max(0, speed * 3.6 / 2) }
    private func noise(_ x: Int, _ y: Int, _ layer: Int, _ salt: Double) -> Double {
        let value = sin(Double(x) * 127.1 + Double(y) * 311.7 + Double(layer) * 74.7 + salt) * 43758.5453
        return value - floor(value)
    }
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            Canvas { context, size in
                guard !reduceMotion, referenceSize.width > 0, referenceSize.height > 0,
                      abs(camera.a * camera.d - camera.b * camera.c) > 0.000001 else { return }
                let area = Double(referenceSize.width * referenceSize.height)
                let spacing = sqrt(area / 18)
                let visible = CGRect(origin: .zero, size: size).applying(camera.inverted())
                    .insetBy(dx: -spacing * 2, dy: -spacing * 2)
                let firstX = Int(floor(visible.minX / spacing))
                let lastX = Int(ceil(visible.maxX / spacing))
                let firstY = Int(floor(visible.minY / spacing))
                let lastY = Int(ceil(visible.maxY / spacing))
                let radians = (direction + 180) * .pi / 180
                let dx = sin(radians), dy = -cos(radians)
                let time = timeline.date.timeIntervalSinceReferenceDate
                let length = min(spacing * 0.65, 22 + speed * 4)
                var paths = Array(repeating: Path(), count: 4)
                let layers = Int(ceil(density))
                guard layers > 0 else { return }
                for x in firstX...lastX {
                    for y in firstY...lastY {
                        for layer in 0..<layers {
                            let fraction = min(1, max(0, density - Double(layer)))
                            guard noise(x, y, layer, 31) < fraction else { continue }
                            let phase = (time * 0.12 + noise(x, y, layer, 19)).truncatingRemainder(dividingBy: 1)
                            let fade = sin(.pi * phase) * sin(.pi * phase)
                            guard fade > 0.03 else { continue }
                            let origin = CGPoint(
                                x: (Double(x) + noise(x, y, layer, 1)) * spacing + dx * (phase - 0.5) * spacing * 2,
                                y: (Double(y) + noise(x, y, layer, 7)) * spacing + dy * (phase - 0.5) * spacing * 2)
                            // Cull in screen coordinates before building any paths.
                            let screen = origin.applying(camera)
                            let extent = length * hypot(camera.a, camera.b) + 8
                            guard CGRect(origin: .zero, size: size).insetBy(dx: -extent, dy: -extent).contains(screen) else { continue }
                            let bucket = min(3, Int(fade * 4))
                            paths[bucket].move(to: origin)
                            paths[bucket].addLine(to: CGPoint(x: origin.x + dx * length,
                                                             y: origin.y + dy * length))
                        }
                    }
                }
                context.concatenate(camera)
                let scale = max(0.001, hypot(camera.a, camera.b))
                // Four batched strokes rather than one render operation per streak.
                for index in paths.indices {
                    context.stroke(paths[index], with: .color(.white.opacity(0.05 * Double(index + 1))),
                        style: StrokeStyle(lineWidth: 0.8 / scale, lineCap: .round))
                }
            }
        }
        .clipped()
    }
}

private struct CircuitWeatherChartValue: Identifiable {
    let date: Date
    let value: Double
    let series: String
    var id: String { "\(date.timeIntervalSince1970)|\(series)" }
}

private struct CircuitSessionWeatherCharts: View {
    let observations: [CircuitWeatherObservation]
    let boundaries: [CircuitWeatherBoundary]
    let precipitation: [CircuitSessionPrecipitation.Sample]
    let precipitationStale: Bool
    let precipitationInterval: Int
    let cursor: Date
    let unavailable: Bool
    let onClose: () -> Void
    private var samples: [CircuitWeatherObservation] { observations.filter { $0.date <= cursor } }
    private var marks: [CircuitWeatherBoundary] { boundaries.filter { $0.date <= cursor } }
    private var domain: ClosedRange<Date> {
        let first = samples.first?.date ?? cursor
        return first...max(first.addingTimeInterval(60), cursor)
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Weather", systemImage: "cloud.sun").font(.headline)
                Spacer()
                Button { AppHaptics.shared.play(.tap); onClose() } label: {
                    Image(systemName: "xmark").frame(width: 36, height: 36)
                }.buttonStyle(.plain)
            }.padding(.horizontal, 18).padding(.top, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if samples.isEmpty {
                        Text(unavailable ? "Local session weather unavailable." : "No weather observation at this replay time.")
                            .foregroundStyle(.secondary).padding(.vertical, 24)
                    } else {
                        plot("Air & track temperature · °C", values: temperatureValues)
                        plot("Precipitation · mm/h · Open-Meteo", values: precipitation.filter {
                            $0.time <= cursor.timeIntervalSince1970 && $0.time >= domain.lowerBound.timeIntervalSince1970
                        }.map { CircuitWeatherChartValue(date: Date(timeIntervalSince1970: $0.time),
                            value: $0.amount, series: "Rain") }, binary: true)
                        plot("Wind · km/h", values: values("Wind", field: { $0.wind.map { $0 * 3.6 } }))
                        if !marks.isEmpty {
                            Text("Session markers").font(.subheadline.bold())
                            ForEach(marks) { mark in
                                HStack {
                                    Text(mark.label)
                                    Spacer()
                                    Text(mark.date, style: .time).monospacedDigit().foregroundStyle(.secondary)
                                }.font(.caption)
                            }
                        }
                        Text("Open-Meteo · model estimate · \(precipitationInterval / 60) min\(precipitationStale ? " · cached" : ""). Not radar; provider may interpolate. Temperatures & wind: LiveTiming.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }.padding(18)
            }.appScrollHaptics()
        }
        .foregroundStyle(.white)
        .background { CircuitFactsMenuGlassBackground().environment(\.circuitDuoClearGlass, true) }
        .preferredColorScheme(.dark)
    }
    private var temperatureValues: [CircuitWeatherChartValue] {
        values("Air", field: { $0.air }) + values("Track", field: { $0.track })
    }
    private func values(_ series: String, field: (CircuitWeatherObservation) -> Double?) -> [CircuitWeatherChartValue] {
        samples.compactMap { sample in
            field(sample).map { CircuitWeatherChartValue(date: sample.date, value: $0, series: series) }
        }
    }
    private func plot(_ title: String, values: [CircuitWeatherChartValue], binary: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.bold())
            if values.isEmpty {
                Text("Not reported").font(.caption).foregroundStyle(.secondary)
            } else {
                Chart {
                    ForEach(values) { point in
                        LineMark(x: .value("Time", point.date), y: .value("Value", point.value))
                            .foregroundStyle(by: .value("Series", point.series))
                            .interpolationMethod(binary ? .stepEnd : .linear)
                    }
                    ForEach(marks) { mark in
                        RuleMark(x: .value("Time", mark.date))
                            .foregroundStyle(.white.opacity(0.18))
                            .lineStyle(StrokeStyle(lineWidth: 0.6, dash: [3, 3]))
                            .annotation(position: .top, alignment: .leading) {
                                Text(mark.label).font(.system(size: 7)).foregroundStyle(.secondary)
                            }
                    }
                    RuleMark(x: .value("Replay", cursor)).foregroundStyle(.white.opacity(0.65))
                }
                .chartXScale(domain: domain)
                .chartForegroundStyleScale(domain: Array(Set(values.map(\.series))).sorted(),
                    range: Array(Set(values.map(\.series))).sorted().map { name in
                        name == "Air" ? Color.cyan : name == "Track" ? Color.orange
                            : name == "Wind" ? Color.mint : Color.blue
                    })
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) {
                    AxisGridLine().foregroundStyle(.white.opacity(0.08))
                    AxisValueLabel(format: AppTimeZone.dateTime.hour().minute())
                } }
                .frame(height: binary ? 90 : 155)
                .accessibilityLabel(title)
            }
        }
    }
}
