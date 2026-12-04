import SwiftUI

// One owner for the scene mode. All session, follow, playback and panel state
// stays in CircuitView; changing the renderer never starts a second replay.
enum CircuitSceneMode: Hashable { case twoD, preparingThreeD, revealingThreeD, threeD, returningToTwoD, revealingTwoD, exitingForSwitch }

extension CircuitView {
    var circuit3DIsAvailable: Bool {
        prototype3DEnabled && circuitBrowsingYear == 2026 && displayedCircuit?.metadata.year == 2026
    }
    var prototype3DRequested: Bool { circuitSceneMode == .preparingThreeD || circuitSceneMode == .revealingThreeD || circuitSceneMode == .threeD }
    var prototype3DPresented: Bool { circuitSceneMode == .exitingForSwitch || circuitSceneMode == .revealingThreeD || circuitSceneMode == .threeD || circuitSceneMode == .returningToTwoD }
    var prototype3DLoading: Bool { circuitSceneMode == .preparingThreeD }
    var prototype3DActive: Bool { circuit3DIsAvailable && prototype3DRequested }

    func toggleCircuitSceneMode() {
        // Grid is a 3D-only mode. Returning to 2D explicitly leaves it.
        if gridPresentation.session != nil { gridPresentation.clear() }
        guard circuitSceneMode != .exitingForSwitch else { return }
        prototype3DError = nil
        if circuitSceneMode == .twoD {
            prototype3DWasRequested = true
            circuitSceneMode = .preparingThreeD
        } else if circuitSceneMode == .threeD {
            // L'inclinaison remonte en 3D ; le rendu confirme le plat, puis fondu court vers la 2D.
            circuitSceneMode = .returningToTwoD
        } else if circuitSceneMode == .returningToTwoD {
            circuitSceneMode = .threeD
        } else {
            circuitSceneMode = .twoD
        }
    }
    func resetCircuitSceneMode() {
        gridPresentation.clear()
        circuitSceneMode = .twoD
        circuitSwitchWas3D = false
        circuit3DExitFinished = false
        prototype3DWasRequested = false
        prototype3DError = nil
        prototype2DMapError = nil
    }
    func sceneWillPrepare(for circuit: FIACircuit) {
        guard prototype3DRequested, displayedCircuit?.menuID == circuit.menuID else { return }
        circuitSceneMode = .preparingThreeD
    }
    func sceneDidPrepare(for circuit: FIACircuit) {
        guard displayedCircuit?.menuID == circuit.menuID else { return }
        if circuitSceneMode == .preparingThreeD {
            withAnimation(.easeInOut(duration: CircuitSceneTransition.handoffDuration)) {
                circuitSceneMode = .revealingThreeD
            }
        } else if circuitSceneMode == .revealingThreeD {
            // Renderer clock confirms the flat fade has finished before relief starts.
            circuitSceneMode = .threeD
        }
    }
    func finishSceneHandoff() async {
        let stage = circuitSceneMode
        guard stage == .revealingTwoD else { return }
        do { try await Task.sleep(nanoseconds: UInt64(CircuitSceneTransition.handoffDuration * 1_000_000_000)) } catch { return }
        guard !Task.isCancelled, circuitSceneMode == stage else { return }
        circuitSceneMode = .twoD
    }
    func sceneDidReturnToFlat(for circuit: FIACircuit) {
        if circuitSceneMode == .exitingForSwitch, displayedCircuit?.menuID == circuit.menuID {
            circuit3DExitFinished = true
            return // Keep the old 3D scene until erasure and GPU confirmation finish.
        }
        guard circuitSceneMode == .returningToTwoD, displayedCircuit?.menuID == circuit.menuID else { return }
        withAnimation(.easeInOut(duration: CircuitSceneTransition.handoffDuration)) { circuitSceneMode = .revealingTwoD }
    }
    func sceneDidFail(_ message: String, for circuit: FIACircuit) {
        guard displayedCircuit?.menuID == circuit.menuID else { return }
        let shouldReport = prototype3DRequested
        circuitSceneMode = .twoD
        circuitSwitchWas3D = false
        circuit3DExitFinished = false
        prototype3DWasRequested = false
        if shouldReport { prototype3DError = message }
        gridPresentation.clear()
    }

    // Return whether the renderer should reset its manual pan. Dismissing a
    // panel or revealing hidden commands consumes the tap without moving it.
    private func consumeSceneControlTap(mediaWasOpen: Bool, commandsWereHidden: Bool) -> Bool {
        if commandsWereHidden || !circuitCommandsAreVisible {
            withAnimation(.easeInOut(duration: 0.35)) { areCircuitControlsVisible = true }
            return true
        }
        if mediaWasOpen || activeSessionPanel == .media {
            dismissSessionMedia()
            return true
        }
        return false
    }
    func handleCircuit3DDriverTap(_ number: Int, mediaWasOpen: Bool, commandsWereHidden: Bool) -> Bool {
        guard !consumeSceneControlTap(mediaWasOpen: mediaWasOpen, commandsWereHidden: commandsWereHidden), !isCircuitTransitioning,
              availableFollowDrivers.contains(number) else { return false }
        beginDriverFollow(number)
        return true
    }
    func handleCircuit3DTap(_ point: CGPoint, mediaWasOpen: Bool, commandsWereHidden: Bool) -> Bool {
        if gridPresentation.session != nil {
            guard !isCircuitTransitioning else { return false }
            selectCircuitSession(nil)
            returnToCircuitOverview()
            return true
        }
        guard !consumeSceneControlTap(mediaWasOpen: mediaWasOpen, commandsWereHidden: commandsWereHidden), !isCircuitTransitioning else { return false }
        handleCircuitTap(point)
        return true
    }

    var circuitSceneModeButton: some View {
        VStack(alignment: .trailing, spacing: 10) {
            if gridPresentation.session == nil {
                circuitRendererModeButton
                if circuitSceneMode == .threeD {
                    Button {
                        isSolarTimePresented = true
                    } label: {
                        Image(systemName: solarClock.weather.layer == .none ? "sun.max.fill" : "cloud.sun.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(realisticSunlight ? .yellow : .white)
                            .frame(width: 44, height: 44)
                            .modifier(CircuitControlGlass(shape: Circle()))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(M3DWeatherText.text("Lighting and weather"))
                    .accessibilityValue(CircuitL10n.text(realisticSunlight ? "Enabled" : "Disabled"))
                    .help(M3DWeatherText.text("Lighting and weather"))
                    .sheet(isPresented: $isSolarTimePresented) {
                        M3DSolarTimeControls(isEnabled: $realisticSunlight, clock: solarClock,
                            circuit: displayedCircuit,
                            referenceDate: { visiblePlaybackDate(at: Date()) ?? selectedCircuitSession?.startDate ?? Date() },
                            dismiss: { isSolarTimePresented = false })
                            .presentationDetents([.height(350), .height(500)])
                            .presentationDragIndicator(.visible)
                            .presentationBackgroundInteraction(.enabled)
                    }
                }
            }
        }
        .onChange(of: gridPresentation.session?.id) { _, session in
            if session != nil { isSolarTimePresented = false; solarClock.editing(false) }
        }
        .onChange(of: circuitSceneMode) { _, mode in
            if mode != .threeD { isSolarTimePresented = false; solarClock.editing(false) }
        }
    }

    private var circuitRendererModeButton: some View {
        Button(action: toggleCircuitSceneMode) {
            ZStack {
                Text(prototype3DRequested ? "2D" : "3D")
                    .font(.system(size: 14, weight: .semibold))
                    .opacity(prototype3DLoading ? 0 : 1)
                if prototype3DLoading { CircuitLoadingIndicator(diameter: 22).allowsHitTesting(false) }
            }
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .modifier(CircuitControlGlass(shape: Circle()))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(circuitSceneMode == .revealingThreeD || circuitSceneMode == .revealingTwoD || circuitSceneMode == .exitingForSwitch)
        .accessibilityLabel(prototype3DLoading ? "Cancel 3D preparation" : prototype3DPresented ? "Switch to 2D" : "Switch to 3D")
    }
}
