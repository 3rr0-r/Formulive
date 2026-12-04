// CircuitView+PlaybackControls.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

extension CircuitView {
    var selectedSessionIsLive: Bool {
        selectedCircuitSession.map { isSessionLive($0, at: Date()) } ?? false
    }

    func availableSessionEnd(_ session: CircuitSessionOption, at now: Date) -> Date {
        if let end = replayDataEnd { return end }
        let start = session.startDate ?? now
        return max(start, min(session.endDate ?? now, now))
    }

    /// Only the continuous downloaded block starting at t0 is seekable.
    /// A background tail probe may already know tfin without having loaded
    /// the intervening minutes: it must not extend the slider across that gap.
    var loadedSessionTimelineBounds: DateInterval? {
        guard let start = replayDataStart, let measuredEnd = replayDataEnd,
              let loadedEnd = bufferedPlaybackEnd(from: start) else { return nil }
        let end = min(measuredEnd, loadedEnd)
        guard end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    var loadedTimelineMinutes: Double {
        guard let bounds = loadedSessionTimelineBounds else { return 0 }
        return bounds.duration / 60
    }

    var sessionTimelineBounds: DateInterval? {
        // Keep the time origin under the finger stable, while exposing newly
        // downloaded continuous data immediately during the same gesture.
        if isScrubbingSession, let replayScrubRange {
            let end = loadedSessionTimelineBounds?.end ?? replayScrubRange.end
            return DateInterval(start: replayScrubRange.start, end: max(replayScrubRange.end, end))
        }
        return loadedSessionTimelineBounds
    }

    var sessionTimelineProgress: Binding<Double> {
        Binding(
            get: {
                sessionTimelineFraction(at: Date())
            },
            set: { progress in
                guard let bounds = sessionTimelineBounds else { return }
                let start = bounds.start, end = bounds.end
                hasPlaybackInteraction = true
                let fraction = min(max(progress, 0), 1)
                playbackDate = start.addingTimeInterval(end.timeIntervalSince(start) * fraction)
                playbackWallClock = Date()
                // Only resume live following when the gesture has ended.
                followsSessionLive = !isScrubbingSession && sessionTimelineReachesLive(at: Date())
                if followsSessionLive { playbackSpeed = 1 }
                refreshReplayPresentation()
            }
        )
    }

    func sessionTimelineReachesLive(at now: Date) -> Bool {
        guard selectedSessionIsLive, isSessionPlaying, let target = playbackDate,
              let live = livePlaybackDate(at: now) else { return false }
        return isAtUserLive(target, live: live)
    }

    var sessionShowsReturnToLive: Bool {
        isScrubbingSession ? replayScrubShowsReturnToLive : selectedSessionIsLive && !followsSessionLive
    }

    func setSessionTimelineEditing(_ editing: Bool) {
        guard editing != isScrubbingSession else { return }
        let now = Date()
        if editing {
            guard let bounds = loadedSessionTimelineBounds else { return }
            replayScrubRange = bounds
            replayScrubShowsReturnToLive = selectedSessionIsLive && !followsSessionLive
            playbackDate = visiblePlaybackDate(at: now) ?? playbackDate
            playbackWallClock = now
            resumeAfterScrubbing = isSessionPlaying
            hasPlaybackInteraction = true
            isScrubbingSession = true
            followsSessionLive = false
        } else {
            if let bounds = loadedSessionTimelineBounds, let cursor = playbackDate {
                playbackDate = min(bounds.end, max(bounds.start, cursor))
            }
            isSessionPlaying = resumeAfterScrubbing
            followsSessionLive = sessionTimelineReachesLive(at: now)
            if followsSessionLive { playbackSpeed = 1 }
            playbackWallClock = now
            isScrubbingSession = false
            replayScrubRange = nil
            refreshReplayPresentation()
        }
    }

    func sessionTimelineFraction(at date: Date) -> Double {
        guard let bounds = sessionTimelineBounds, bounds.duration > 0 else { return 0 }
        let cursor = visiblePlaybackDate(at: date) ?? bounds.start
        return min(max(cursor.timeIntervalSince(bounds.start) / bounds.duration, 0), 1)
    }

    func sessionIconButton(
        _ icon: String,
        label: String,
        assetName: String? = nil,
        selected: Bool = false,
        tint: Color = .white,
        bounds: ClosedRange<CGFloat>? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: { AppHaptics.shared.play(.tap); action() }) {
            Group {
                if let assetName {
                    Image(assetName)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 26, height: 26)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .semibold))
                }
            }
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .modifier(CircuitControlGlass(shape: Circle()))
                .overlay {
                    if selected {
                        Circle().strokeBorder(Color.white.opacity(0.4), lineWidth: 1)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(CircuitL10n.text(label))
        .modifier(CircuitWholeCommandVisibility(bounds: bounds))
    }

    var circuitControlsToggle: some View {
        Button {
            AppHaptics.shared.play(.tap)
            isFilterPopoverPresented = false
            withAnimation(.easeInOut(duration: 0.35)) {
                areCircuitControlsVisible.toggle()
            }
        } label: {
            Image(systemName: "chevron.forward")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .rotationEffect(.degrees(circuitCommandsAreVisible ? 90 : -90))
                .frame(width: 44, height: 44)
                .modifier(CircuitControlGlass(shape: Circle()))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(CircuitL10n.text(circuitCommandsAreVisible ? "Hide circuit controls" : "Show circuit controls"))
    }

    @ViewBuilder
    func boundedSessionControlRail(in size: CGSize, height: CGFloat, bounds: ClosedRange<CGFloat>) -> some View {
        let extraLiveHeight: CGFloat = sessionShowsReturnToLive ? 54 : 0 // bouton « Return to live »
        let sceneModeHeight: CGFloat = circuit3DIsAvailable ? 54 : 0
        // La frise n'occupe que 80 % de `sliderHeight` : elle cède toute la place de la pastille, même plafonnée à 240.
        let sliderHeight = max(32, min(240, height - 272 - sceneModeHeight) - extraLiveHeight / 0.8)
        if activeSessionPanel == .media && height < 304 + extraLiveHeight + sceneModeHeight {
            // On short screens the controls scroll inside their own column,
            // never enlarging the scene or covering the bottom filter.
            ScrollView(.vertical) {
                sessionControlRail(in: size, sliderHeight: sliderHeight, bounds: bounds)
            }.appScrollHaptics(axis: .vertical)
            .scrollIndicators(.hidden)
            .frame(width: 44, height: max(44, height - 54), alignment: .top)
        } else {
            sessionControlRail(in: size, sliderHeight: sliderHeight, bounds: bounds)
        }
    }

    func sessionControlRail(in size: CGSize, sliderHeight: CGFloat, bounds: ClosedRange<CGFloat>) -> some View {
        VStack(alignment: .trailing, spacing: 10) {
            if circuit3DIsAvailable {
                circuitSceneModeButton.appHapticTap()
                    .modifier(CircuitWholeCommandVisibility(bounds: bounds))
                    .modifier(CircuitCommandRetraction(visible: circuitCommandsAreVisible))
            }
            // Measure the opener and the expanded media bar together. Outside
            // taps can dismiss it without intercepting other circuit controls.
            VStack(spacing: 10) {
                sessionIconButton(
                    activeSessionPanel == .media ? "chevron.up" : "play",
                    label: activeSessionPanel == .media ? "Close playback controls" : "Playback controls",
                    selected: activeSessionPanel == .media, bounds: bounds
                ) {
                    if activeSessionPanel == .media { dismissSessionMedia() }
                    else {
                        withAnimation(.easeInOut(duration: 0.25)) { activeSessionPanel = .media }
                    }
                }
                if sessionShowsReturnToLive {
                    returnToLiveButton(bounds: bounds)
                }
                if activeSessionPanel == .media {
                    // Only the transport rail refreshes its elapsed time and
                    // slider. The large viewport keeps stable replay anchors.
                    TimelineView(.animation(minimumInterval: 0.2,
                        paused: scenePhase == .background || !isSessionPlaying)) { timeline in
                        sessionMediaPanel(height: sliderHeight, bounds: bounds, at: timeline.date)
                    }
                        .transition(.opacity)
                }
            }
            .frame(width: 44)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: CircuitMediaBoundsPreferenceKey.self,
                        value: geometry.frame(in: .named("circuitMediaSurface"))
                    )
                }
            }

            .modifier(CircuitCommandRetraction(visible: circuitCommandsAreVisible))

            Button {
                AppHaptics.shared.play(.tap)
                penaltiesUnread = false
                isPenaltiesPresented = true
            } label: {
                Image(systemName: "exclamationmark")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(penaltiesUnread ? Color.red : Color.white)
                    .symbolEffect(.pulse, options: .repeating, isActive: penaltiesUnread)
                    .frame(width: 44, height: 44)
                    .modifier(CircuitControlGlass(shape: Circle()))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(CircuitL10n.text("Race decisions"))
            .modifier(CircuitCommandRetraction(visible: circuitCommandsAreVisible))

            sessionIconButton("cloud.sun", label: "Show weather", selected: isSessionWeatherVisible, bounds: bounds) {
                withAnimation(.easeInOut(duration: 0.25)) { isSessionWeatherVisible.toggle() }
            }
            .modifier(CircuitCommandRetraction(visible: circuitCommandsAreVisible))

            sessionIconButton("stopwatch", label: "Pit lane", assetName: "PitstopGun", selected: isPitLanePresented, bounds: bounds) {
                presentPitLane()
            }
            .modifier(CircuitCommandRetraction(visible: circuitCommandsAreVisible))

            sessionIconButton(
                "list.number", label: "Session standings",
                selected: isCircuitInfoPresented, bounds: bounds
            ) {
                activeSessionPanel = nil
                presentCircuitInfo()
            }
            .modifier(CircuitCommandRetraction(visible: circuitCommandsAreVisible))
            if activeSessionPanel != .media {
                followZoomMenu
                    .modifier(CircuitWholeCommandVisibility(bounds: bounds))
                    .modifier(CircuitCommandRetraction(visible: circuitCommandsAreVisible))
                if followedDriverNumber != nil || focusedMarkerLabel != nil {
                    sessionIconButton("arrow.up.left.and.arrow.down.right", label: "Overview", bounds: bounds) {
                        returnToCircuitOverview()
                    }
                    .modifier(CircuitCommandRetraction(visible: circuitCommandsAreVisible))
                }
            }
        }
        .frame(width: 44, alignment: .topTrailing)
    }

    /// Pastille rouge de la barre de droite : visible dès que le lecteur n'est pas sur le direct.
    /// Appui : retour au direct. Appui long : l'heure affichée au début de l'appui devient le direct.
    func returnToLiveButton(bounds: ClosedRange<CGFloat>?) -> some View {
        CircuitReturnToLiveButton(
            cursor: { visiblePlaybackDate(at: $0) },
            onTap: { returnToSessionLive() },
            onHold: { cursor, pressedAt in setSessionLiveDelay(cursor: cursor, pressedAt: pressedAt) })
            .modifier(CircuitWholeCommandVisibility(bounds: bounds))
    }

    func setSessionLiveDelay(cursor: Date, pressedAt: Date) {
        guard selectedSessionIsLive, replayDataEnd != nil else { return }
        // Un hold au bord du direct (ou devant) remet le retard à zéro.
        liveVideoDelay = max(0, pressedAt.timeIntervalSince(cursor) - feedDelay)
        returnToSessionLive()
    }

    func sessionMediaPanel(height: CGFloat, bounds: ClosedRange<CGFloat>, at now: Date) -> some View {
        VStack(spacing: 10) {
            sessionIconButton(isSessionPlaying ? "pause.fill" : "play.fill",
                label: isSessionPlaying ? "Pause" : "Play session", bounds: bounds) {
                toggleSessionPlayback()
            }
            .disabled(loadedSessionTimelineBounds == nil || isLoadingCars)

            Group {
                if isSpeedEditorOpen {
                    CircuitVerticalSpeedSlider(speed: playbackSpeedBinding)
                } else {
                    // Même frise que sur Duo : déplacement relatif sous un
                    // repère fixe, échelle constante et nouvelles données accessibles.
                    CircuitPlaybackTimeRuler(progress: sessionTimelineProgress,
                        displayedProgress: sessionTimelineFraction(at: now),
                        duration: sessionTimelineBounds?.duration ?? 0, axis: .vertical,
                        editingChanged: setSessionTimelineEditing)
                }
            }
            .frame(width: 44, height: isSpeedEditorOpen ? height : height * 0.8)
            .modifier(CircuitWholeCommandVisibility(bounds: bounds))

            Button {
                AppHaptics.shared.play(.tap)
                withAnimation(.easeInOut(duration: 0.2)) { isSpeedEditorOpen.toggle() }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: isSpeedEditorOpen ? "clock" : "speedometer")
                        .font(.system(size: 16, weight: .semibold))
                    if !isSpeedEditorOpen {
                        Text(verbatim: CircuitPlaybackSpeedScale.label(playbackSpeed))
                            .font(.system(size: 8, weight: .semibold))
                    }
                }
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .modifier(CircuitControlGlass(shape: Circle()))
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(CircuitL10n.text(isSpeedEditorOpen
                ? "Return to the timeline" : "Adjust playback speed"))
            .modifier(CircuitWholeCommandVisibility(bounds: bounds))
        }
        .frame(width: 44)
    }

    var playbackSpeedBinding: Binding<Double> {
        Binding(get: { playbackSpeed }, set: { value in
            let candidate = CircuitPlaybackSpeedScale.quantized(value)
            if candidate != playbackSpeed {
                AppHaptics.shared.play(abs(candidate - 1) < 0.001 ? .snap : .selection)
            }
            setPlaybackSpeed(value)
        })
    }

    func setPlaybackSpeed(_ value: Double) {
        let speed = CircuitPlaybackSpeedScale.quantized(value)
        guard speed != playbackSpeed else { return }
        let now = Date()
        playbackDate = (followsSessionLive ? livePlaybackDate(at: now) : visiblePlaybackDate(at: now)) ?? playbackDate
        playbackWallClock = now
        hasPlaybackInteraction = true
        playbackSpeed = speed
        // Slowing/accelerating a live session switches to replay at this point.
        if abs(speed - 1) > 0.001 { followsSessionLive = false }
        refreshReplayPresentation()
    }

    func seekSession(by seconds: TimeInterval) {
        guard let bounds = loadedSessionTimelineBounds else { return }
        let start = bounds.start, end = bounds.end
        let now = Date()
        let cursor = followsSessionLive ? livePlaybackDate(at: now) : visiblePlaybackDate(at: now)
        let target = min(end, max(start, (cursor ?? start).addingTimeInterval(seconds)))
        playbackDate = target
        playbackWallClock = now
        hasPlaybackInteraction = true
        followsSessionLive = false
        if seconds > 0, selectedSessionIsLive, isSessionPlaying,
           let live = livePlaybackDate(at: now), isAtUserLive(target, live: live) {
            followsSessionLive = true
            playbackSpeed = 1
            playbackDate = live
        }
        refreshReplayPresentation()
    }

    var sessionElapsedDescription: String {
        sessionElapsedDescription(at: Date())
    }

    func sessionElapsedDescription(at now: Date) -> String {
        guard let bounds = sessionTimelineBounds else { return "00:00" }
        let start = bounds.start, end = bounds.end
        let cursor = min(end, max(start, visiblePlaybackDate(at: now) ?? start))
        let seconds = max(0, Int(cursor.timeIntervalSince(start)))
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
        }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    func toggleSessionPlayback() {
        guard let start = replayDataStart, let end = replayDataEnd, !isLoadingCars else { return }
        hasPlaybackInteraction = true
        playbackDate = visiblePlaybackDate(at: Date()) ?? start
        playbackWallClock = Date()
        if isSessionPlaying {
            isSessionPlaying = false
            followsSessionLive = false
        } else {
            if (playbackDate ?? start) >= end && !selectedSessionIsLive { playbackDate = start }
            isSessionPlaying = true
        }
        refreshReplayPresentation()
    }

    func returnToSessionLive() {
        guard selectedSessionIsLive, let end = replayDataEnd else { return }
        hasPlaybackInteraction = true
        playbackWallClock = Date()
        playbackDate = livePlaybackDate(at: playbackWallClock) ?? end
        followsSessionLive = true
        playbackSpeed = 1
        isSessionPlaying = true
        refreshReplayPresentation()
    }

}

/// L'instant et le curseur sont relevés quand le doigt se pose, pas quand l'appui long est reconnu.
struct CircuitReturnToLiveButton: View {
    let cursor: (Date) -> Date?
    let onTap: () -> Void
    let onHold: (_ cursor: Date, _ pressedAt: Date) -> Void
    @State private var press: (cursor: Date, date: Date)?
    @State private var held = false
    @State private var pressing = false

    var body: some View {
        Image(systemName: "circle.fill")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.red)
            .frame(width: 44, height: 44)
            .modifier(CircuitControlGlass(shape: Circle()))
            .contentShape(Circle())
            .scaleEffect(pressing ? 1.18 : 1)
            .animation(.easeOut(duration: 0.2), value: pressing)
            .onTapGesture {
                guard !held else { return }
                AppHaptics.shared.play(.tap)
                onTap()
            }
            .onLongPressGesture(minimumDuration: 0.6, maximumDistance: 30) {
                guard let press else { return }
                held = true
                AppHaptics.shared.play(.snap)
                onHold(press.cursor, press.date)
            } onPressingChanged: { active in
                pressing = active
                guard active else { return }
                held = false
                let now = Date()
                press = cursor(now).map { ($0, now) }
            }
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(CircuitL10n.text("Return to live"))
            .accessibilityAction { onTap() }
            .accessibilityAction(named: Text(verbatim: CircuitL10n.text("Set as live time"))) {
                let now = Date()
                if let value = cursor(now) { onHold(value, now) }
            }
    }
}
