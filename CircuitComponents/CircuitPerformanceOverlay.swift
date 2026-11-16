import SwiftUI
import UIKit
import QuartzCore
import Combine
import Darwin

/// Diagnostics localisés : seul ce petit sous-arbre observe les mesures.
/// Le CADisplayLink mesure la disponibilité du thread principal, pas les
/// images réellement présentées par le GPU. Voir aussi les updates du circuit.
@MainActor
struct CircuitPerformanceOverlay: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var monitor = CircuitPerformanceMonitor()

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: monitor.localizedCpuText).foregroundStyle(.white)
            Text(verbatim: monitor.localizedMemoryText).foregroundStyle(.cyan)
            Text(verbatim: monitor.localizedFrameText).foregroundStyle(monitor.isSlow ? .orange : .green)
            Text(verbatim: monitor.localizedCircuitText).foregroundStyle(.white.opacity(0.85))
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .monospacedDigit()
        .fixedSize(horizontal: true, vertical: true)
        .transaction { $0.animation = nil }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { if scenePhase == .active { monitor.start() } }
        .onDisappear { monitor.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { monitor.start() } else { monitor.stop() }
        }
    }
}

/// Pas d'ObservableObject ici : enregistrer une frame ne redessine aucune vue.
@MainActor
enum CircuitRenderCounter {
    private static var count = 0
    private static var previousDate: Date?

    static func record(_ date: Date) {
        guard CIRCUIT_DEBUG_PERFORMANCE || CIRCUIT_DEBUG_PERFORMANCE_LOGS else { return }
        guard date != previousDate else { return }
        previousDate = date
        count += 1
    }

    static func drain() -> Int {
        defer { count = 0 }
        return count
    }
}

@MainActor
private final class CircuitPerformanceMonitor: NSObject, ObservableObject {
    @Published private(set) var cpuText = "CPU app : — (100 % = 1 cœur)"
    @Published private(set) var memoryText = "RAM app : —"
    @Published private(set) var frameText = "UI : — fps"
    @Published private(set) var circuitText = "Circuit : — updates/s"
    @Published private(set) var isSlow = false

    private var displayCPU: Double?
    private var displayMemory: (megabytes: Double, percent: Double)?
    private var displayFrames: (fps: Double, low: Double, maximumMS: Double, circuit: Double)?
    private var hasMeasurement = false

    var localizedCpuText: String {
        guard hasMeasurement else { return CircuitL10n.text("App CPU: — (100% = 1 core)") }
        guard let displayCPU else { return CircuitL10n.text("App CPU: unavailable") }
        return CircuitL10n.format("App CPU: %.1f %% (1 core)", displayCPU)
    }
    var localizedMemoryText: String {
        guard hasMeasurement else { return CircuitL10n.text("App RAM: —") }
        guard let displayMemory else { return CircuitL10n.text("App RAM: unavailable") }
        return CircuitL10n.format("App RAM: %.1f MB · %.1f %% of device", displayMemory.megabytes, displayMemory.percent)
    }
    var localizedFrameText: String {
        guard let displayFrames else { return CircuitL10n.text("UI: — fps") }
        return CircuitL10n.format("UI ≈ %.0f fps · 5%% low %.0f · max %.0f ms",
            displayFrames.fps, displayFrames.low, displayFrames.maximumMS)
    }
    var localizedCircuitText: String {
        guard let displayFrames else { return CircuitL10n.text("Circuit: — updates/s") }
        return CircuitL10n.format("Circuit: %.0f/s · target %.0f Hz", displayFrames.circuit, CircuitFramePolicy.target)
    }

    private var link: CADisplayLink?
    private var windowStart: CFTimeInterval?
    private var previousTimestamp: CFTimeInterval?
    private var frames = 0
    private var low5FPS: Double = 0
    private var worstFrame: CFTimeInterval = 0
    private var previousCPU: Double?
    private var previousCPUWall: CFTimeInterval?
    private var intervals: [Double] = []
    private var worstGapStart: CFTimeInterval = 0
    private var worstGapEnd: CFTimeInterval = 0
    private var minimumScheduledHz = Double.infinity
    private var lastDropLog: CFTimeInterval = -.infinity
    private var lastSummary: CFTimeInterval = 0
    private var wasSlow = false
    private var warmupUntil: CFTimeInterval = 0

    @MainActor
    private final class WeakTarget: NSObject {
        weak var owner: CircuitPerformanceMonitor?
        init(_ owner: CircuitPerformanceMonitor) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.tick(link)
        }
    }

    func start() {
        guard link == nil else { return }
        windowStart = nil
        previousTimestamp = nil
        frames = 0
        worstFrame = 0
        intervals.removeAll(keepingCapacity: true)
        intervals.reserveCapacity(256)
        minimumScheduledHz = .infinity
        lastDropLog = -.infinity
        wasSlow = false
        lastSummary = CACurrentMediaTime()
        warmupUntil = lastSummary + 1
        previousCPU = Self.cpuSeconds()
        previousCPUWall = CACurrentMediaTime()
        _ = CircuitRenderCounter.drain()
        let link = CADisplayLink(target: WeakTarget(self), selector: #selector(WeakTarget.tick(_:)))
        let target = Float(CircuitFramePolicy.target)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, target), maximum: target, preferred: target)
        link.add(to: .main, forMode: .common)
        self.link = link
        let promotion = (Bundle.main.object(forInfoDictionaryKey: "CADisableMinimumFrameDurationOnPhone") as? NSNumber)?.boolValue == true
        let device = ProcessInfo.processInfo
        let header = "START revision=formulive-v15-visible-renderers-map-cache target=\(Int(target))Hz screenMax=\(UIScreen.main.maximumFramesPerSecond)Hz ProMotionKey=\(promotion) lowPower=\(device.isLowPowerModeEnabled) thermal=\(thermalDescription) cores=\(device.activeProcessorCount)"
        CircuitPerformanceDiagnostics.shared.log(header)
        if !promotion && UIDevice.current.userInterfaceIdiom == .phone && UIScreen.main.maximumFramesPerSecond > 60 {
            CircuitPerformanceDiagnostics.shared.log("CONFIG: ajouter CADisableMinimumFrameDurationOnPhone=true dans Info.plist pour autoriser les frequences superieures a 60Hz sur iPhone")
        }
    }

    func stop() {
        link?.invalidate()
        link = nil
        windowStart = nil
        previousTimestamp = nil
        CircuitPerformanceDiagnostics.shared.setRenderingActive(false)
    }

    private func tick(_ link: CADisplayLink) {
        // Arrival wall time catches a main-thread stall even if the display
        // link's timestamp refers to an older scheduled frame.
        let time = CACurrentMediaTime()
        guard let start = windowStart else {
            windowStart = time
            previousTimestamp = time
            _ = CircuitRenderCounter.drain()
            return
        }
        if let previousTimestamp {
            let gap = time - previousTimestamp
            if intervals.count < 1024 { intervals.append(gap) }
            if gap > worstFrame {
                worstFrame = gap
                worstGapStart = previousTimestamp
                worstGapEnd = time
            }
        }
        previousTimestamp = time
        frames += 1
        let elapsed = time - start
        let expected = max(link.targetTimestamp - link.timestamp, 0.001)
        minimumScheduledHz = min(minimumScheduledHz, 1 / expected)
        guard elapsed >= 1 else { return }

        // Seulement une publication et deux lectures système par seconde.
        let wall = CACurrentMediaTime()
        let cpu = Self.cpuSeconds()
        hasMeasurement = true
        if let cpu, let previousCPU, let previousCPUWall, wall > previousCPUWall {
            displayCPU = max(0, (cpu - previousCPU) / (wall - previousCPUWall) * 100)
            cpuText = String(format: "CPU app : %.1f %% (1 cœur)", max(0, (cpu - previousCPU) / (wall - previousCPUWall) * 100))
        } else { displayCPU = nil; cpuText = "CPU app : indisponible" }
        previousCPU = cpu
        previousCPUWall = wall

        let bytes = Self.footprint()
        if let bytes {
            let percent = Double(bytes) / Double(ProcessInfo.processInfo.physicalMemory) * 100
            displayMemory = (Double(bytes) / 1_048_576, percent)
            memoryText = String(format: "RAM app : %.1f Mo · %.1f %% appareil", Double(bytes) / 1_048_576, percent)
        } else { displayMemory = nil; memoryText = "RAM app : indisponible" }

        let fps = Double(frames) / elapsed
        let slowestCount = max(1, Int(ceil(Double(intervals.count) * 0.05)))
        let slowest = intervals.sorted(by: >).prefix(slowestCount)
        let slowestDuration = slowest.reduce(0, +)
        low5FPS = slowestDuration > 0 ? Double(slowest.count) / slowestDuration : 0
        let circuitRate = Double(CircuitRenderCounter.drain()) / elapsed
        displayFrames = (fps, low5FPS, worstFrame * 1000, circuitRate)
        isSlow = fps < min(60, CircuitFramePolicy.target) * 0.92 || worstFrame > 1 / 60.0 * 1.75
        frameText = String(format: "UI ≈ %.0f fps · 5%% low %.0f · max %.0f ms", fps, low5FPS, worstFrame * 1000)
        circuitText = String(format: "Circuit : %.0f/s · cible %.0f Hz", circuitRate, CircuitFramePolicy.target)
        reportWindow(start: start, end: time, fps: fps, circuitRate: circuitRate)
        frames = 0
        worstFrame = 0
        intervals.removeAll(keepingCapacity: true)
        minimumScheduledHz = .infinity
        windowStart = time
    }

    private var thermalDescription: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    private func reportWindow(start: Double, end: Double, fps: Double, circuitRate: Double) {
        guard CIRCUIT_DEBUG_PERFORMANCE_LOGS, end >= warmupUntil else { return }
        let diagnostics = CircuitPerformanceDiagnostics.shared
        let window = diagnostics.snapshot(from: start, to: end)
        let sorted = intervals.sorted()
        let p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * 0.95))] * 1000
        let metrics = String(format: "UI=%.1ffps low5=%.1ffps circuit=%.1f/s cible=%.0fHz scheduledMin=%.0fHz p95=%.1fms max=%.1fms ",
            fps, low5FPS, circuitRate, CircuitFramePolicy.target, minimumScheduledHz, p95, worstFrame * 1000)
            + "\(cpuText) | \(memoryText) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled) thermal=\(thermalDescription)"
        // Below the 60Hz floor OR a major hitch, even when the mean is good.
        // Also report a persistent >20% miss against the configured objective.
        let targetMiss = fps < CircuitFramePolicy.target * 0.8
            || (circuitRate > 0 && circuitRate < CircuitFramePolicy.target * 0.8)
        let slow = window.animating && (isSlow || targetMiss)
        if slow && end - lastDropLog >= 2 {
            let gap = diagnostics.snapshot(from: worstGapStart, to: worstGapEnd)
            let kind = isSlow ? "DROP " : "TARGET_MISS "
            diagnostics.log(kind + metrics + " | fenetre: " + window.detail
                + " | pire_intervalle: " + gap.detail)
            lastDropLog = end
            wasSlow = true
        } else if !slow && wasSlow {
            let kind = window.animating ? "RECOVERY " : "IDLE "
            diagnostics.log(kind + metrics + " | animationActive=\(window.animating)")
            wasSlow = false
        }
        if end - lastSummary >= 15 {
            diagnostics.log("SUMMARY " + metrics + " | animationActive=\(window.animating) | " + window.detail)
            lastSummary = end
        }
    }

    private static func cpuSeconds() -> Double? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
    }

    private static func footprint() -> UInt64? {
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? UInt64(info.phys_footprint) : nil
    }
}
