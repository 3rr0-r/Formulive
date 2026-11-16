import SwiftUI
import Observation
import Foundation
import QuartzCore
import Combine
import CoreLocation

/// UI time is independent from replay time. Only the published override is read
/// by CircuitView: dragging does not invalidate the whole scene at every event.
@MainActor @Observable
final class M3DSolarClock {
    let weather = M3DWeatherState()
    private(set) var isManual = false
    private(set) var minutes: Double = 720
    private(set) var overrideDate: Date?
    private(set) var isEditing = false
    private var day = Date()
    private(set) var timeZone = TimeZone(secondsFromGMT: 0)!
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = timeZone
        return value
    }
    var zoneLabel: String { timeZone.identifier }
    private func localMinutes(_ date: Date) -> Double {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return Double((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }
    func setTimeZone(_ zone: TimeZone, reference: Date) {
        guard zone != timeZone else { return }
        let instant = overrideDate ?? reference
        timeZone = zone
        day = calendar.startOfDay(for: instant)
        minutes = localMinutes(instant)
        // Keep the same absolute instant when metadata becomes available.
    }
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var lastPublish: CFTimeInterval = -100

    nonisolated static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
    nonisolated static func minuteOfDay(_ date: Date) -> Double {
        date.timeIntervalSince(utcCalendar.startOfDay(for: date)) / 60
    }
    nonisolated static func timeLabel(_ value: Double) -> String {
        let rounded = min(1439, max(0, Int(value.rounded())))
        return String(format: "%02d:%02d", rounded / 60, rounded % 60)
    }
    func prepare(reference: Date) {
        guard !isManual else { return }
        day = calendar.startOfDay(for: reference)
        minutes = min(1439, max(0, localMinutes(reference)))
    }
    func setManual(_ value: Bool, reference: Date) {
        pending?.cancel(); pending = nil
        if value { prepare(reference: reference) }
        isManual = value
        if !value { prepare(reference: reference) }
        publish()
    }
    func setMinutes(_ value: Double) {
        minutes = min(1439, max(0, value.rounded()))
        isManual = true
        let now = CACurrentMediaTime()
        if now - lastPublish >= 1.0/12.0 {
            pending?.cancel(); pending = nil; publish()
        } else if pending == nil {
            pending = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(85)) } catch { return }
                guard let self else { return }
                pending = nil; publish()
            }
        }
    }
    func editing(_ value: Bool) {
        isEditing = value
        if !value { pending?.cancel(); pending = nil; publish() }
    }
    func chooseNoon(reference: Date, location: M3DSolarLocation) {
        pending?.cancel(); pending = nil
        let candidates = [-86400.0, 0, 86400.0].map {
            M3DSolarPosition.solarNoon(on: reference.addingTimeInterval($0), location: location)
        }
        let noon = candidates.first { calendar.isDate($0, inSameDayAs: reference) }
            ?? M3DSolarPosition.solarNoon(on: reference, location: location)
        day = calendar.startOfDay(for: noon)
        minutes = localMinutes(noon)
        isManual = true; publish()
    }
    func reset() {
        weather.reset()
        pending?.cancel(); pending = nil
        isManual = false; isEditing = false; overrideDate = nil
        timeZone = TimeZone(secondsFromGMT: 0)!
    }
    private func publish() {
        lastPublish = CACurrentMediaTime()
        guard isManual else { overrideDate = nil; return }
        let value = Int(minutes)
        overrideDate = calendar.date(bySettingHour: value / 60, minute: value % 60,
                                    second: 0, of: day, matchingPolicy: .nextTime,
                                    repeatedTimePolicy: .first)
        if let overrideDate { minutes = localMinutes(overrideDate) }
    }
}

struct M3DSolarTimeControls: View {
    @Binding var isEnabled: Bool
    @Bindable var clock: M3DSolarClock
    let circuit: FIACircuit?
    let referenceDate: () -> Date
    let dismiss: () -> Void
    @State private var location: M3DSolarLocation?

    private func text(_ key: String) -> String { CircuitL10n.text(key) }
    private var manual: Binding<Bool> {
        Binding(get: { clock.isManual }, set: { clock.setManual($0, reference: referenceDate()) })
    }
    private var sliderValue: Binding<Double> {
        Binding(get: { clock.minutes }, set: { clock.setMinutes($0) })
    }
    private var timeControlsEnabled: Bool { isEnabled || clock.weather.layer != .none }
    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(M3DWeatherText.text("Lighting and weather")).font(.headline)
                Spacer()
                Button(action: dismiss) { Image(systemName: "xmark.circle.fill").font(.title3) }
                    .accessibilityLabel(text("Close"))
            }
            Toggle(text("Realistic sunlight"), isOn: $isEnabled)
            M3DWeatherControls(state: clock.weather)
            Divider()
            Picker(M3DWeatherText.text("Shared time"), selection: manual) {
                Text(text("Automatic time")).tag(false)
                Text(text("Custom time")).tag(true)
            }.pickerStyle(.segmented).disabled(!timeControlsEnabled)
            VStack(spacing: 10) {
                HStack {
                    Label(M3DWeatherText.text("Shared time"), systemImage: "clock")
                    Spacer()
                    Text(verbatim: M3DSolarClock.timeLabel(clock.minutes)).monospacedDigit()
                }.font(.subheadline)
                Slider(value: sliderValue, in: 0...1439, step: 1, onEditingChanged: clock.editing)
                    .accessibilityLabel(M3DWeatherText.text("Shared time"))
                    .accessibilityValue(M3DSolarClock.timeLabel(clock.minutes))
                HStack {
                    Text("00:00"); Spacer(); Text("12:00"); Spacer(); Text("23:59")
                }.font(.caption).foregroundStyle(.secondary)
            }.disabled(!timeControlsEnabled)
            HStack {
                Button(text("Solar noon")) {
                    if let location { clock.chooseNoon(reference: referenceDate(), location: location) }
                }.disabled(!timeControlsEnabled || location == nil)
                Spacer()
                Button(text("Automatic time")) {
                    clock.setManual(false, reference: referenceDate())
                    clock.prepare(reference: referenceDate())
                }.disabled(!timeControlsEnabled || !clock.isManual)
            }.font(.subheadline)
            Text(verbatim: clock.zoneLabel).font(.caption.monospaced()).foregroundStyle(.secondary)
            Text(M3DWeatherText.text("The selected time controls sunlight and weather. Replay time is unchanged."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(18)
        }
        .frame(width: 310,height: min(650,UIScreen.main.bounds.height-160))
        .onAppear { clock.prepare(reference: referenceDate()) }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in
            clock.prepare(reference: referenceDate())
        }
        .task(id: circuit?.menuID) {
            location = nil
            guard let circuit else { return }
            guard let resolved = try? await PrototypeMapServer.shared.solarLocation(for: circuit),
                  !Task.isCancelled else { return }
            location = resolved
            // Geographic coordinates, never circuit-name aliases or phone location.
            let key = "circuitSolarTimeZone.\(resolved.latitude).\(resolved.longitude)"
            if let identifier = UserDefaults.standard.string(forKey: key),
               let zone = TimeZone(identifier: identifier) {
                clock.setTimeZone(zone, reference: referenceDate())
                return
            }
            let geocoder = CLGeocoder()
            let point = CLLocation(latitude: resolved.latitude, longitude: resolved.longitude)
            let placemarks = try? await geocoder.reverseGeocodeLocation(point)
            guard !Task.isCancelled, let zone = placemarks?.first?.timeZone else { return }
            UserDefaults.standard.set(zone.identifier, forKey: key)
            clock.setTimeZone(zone, reference: referenceDate())
        }
    }
}
