// CircuitView+Information.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

extension CircuitView {
    func presentCircuitInfo() {
        guard !isPaddockExpanded,
              !isCircuitTransitioning,
              (displayedCircuit ?? selectedCircuit) != nil else {
            return
        }

        let diagnostics = CircuitPerformanceDiagnostics.shared
        diagnostics.noteTransition(selectedCircuitSession != nil ? "StandingsOpen" : "CircuitInfoOpen", expectedDuration: 0.8)
        let setup = diagnostics.begin("InfoOpenSetup")
        defer { diagnostics.end(setup) }
        synchronizeReplayAnchor(at: Date())
        returnToCircuitOverview()
        isFilterPopoverPresented = false
        circuitInfoDetent = .medium
        withAnimation(.easeInOut(duration: 0.3)) {
            circuitInfoSceneRect = selectedCircuitSession != nil
                && circuitViewportSize.width > 0
                ? upperHalfCircuitRect(in: circuitViewportSize) : nil
            isCircuitInfoPresented = true
        }
    }

    /// Lets the user reveal the information without touching the arrow.
    /// A clear upward swipe anywhere on the circuit opens the sheet.
    var circuitInfoRevealGesture: some Gesture {
        DragGesture(minimumDistance: 18)
            .onEnded { value in
                let vertical = value.translation.height
                let horizontal = value.translation.width

                guard vertical < -32,
                      abs(vertical) > abs(horizontal) * 1.15 else {
                    return
                }

                presentCircuitInfo()
            }
    }

    @ViewBuilder
    func circuitInfoSheet(
        _ circuit: FIACircuit
    ) -> some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Keep the title outside the scroll view: dragging it resizes
                // the sheet while the statistics remain independently scrollable.
                circuitInfoGrabHeader(circuit)

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 0) {
                        circuitInfoCard(circuit)
                            .padding(.top, 8)
                        Color.clear.frame(height: 100)
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                .scrollBounceBehavior(.always)
                .scrollIndicators(.visible)
                .scrollClipDisabled(false)
            }
            // Detail screens explicitly restore their navigation bar so the
            // native Back button returns to this same infographic.
            .toolbar(.hidden, for: .navigationBar)
        }
        .background {
            CircuitFactsMenuGlassBackground()
                .ignoresSafeArea()
        }
        .tint(.white)
        .preferredColorScheme(.dark)
    }

    /// Fixed header: the circuit name, event and year form a large drag target
    /// for expanding the sheet to its large detent.
    @ViewBuilder
    func circuitInfoGrabHeader(
        _ circuit: FIACircuit
    ) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: circuit.metadata.circuit)
                    .font(
                        .system(
                            size: 30,
                            weight: .bold,
                            design: .rounded
                        )
                    )
                    .foregroundStyle(.white)

                Text(verbatim: circuit.metadata.event)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2)
            }

            Spacer(minLength: 12)

            // Raw string: never formatted as “2 026”.
            Text(verbatim: String(circuit.metadata.year))
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(
                    Color.white.opacity(0.10),
                    in: Capsule()
                )
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(circuitInfoHeaderDragGesture)
        .accessibilityAction(named: Text(verbatim: CircuitL10n.text("Expand circuit information"))) {
            expandCircuitInfoFromHeader()
        }
    }

    var circuitInfoHeaderDragGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                let vertical = value.translation.height
                let horizontal = value.translation.width
                guard vertical < -24,
                      abs(vertical) > abs(horizontal) * 1.15 else { return }
                expandCircuitInfoFromHeader()
            }
    }

    func expandCircuitInfoFromHeader() {
        guard circuitInfoDetent != .large else { return }
        withAnimation(.easeInOut(duration: 0.28)) {
            circuitInfoDetent = .large
        }
    }

    // ========================================================
    // MARK: - CIRCUIT SELECTOR
    // ========================================================

    var selectedCircuit: FIACircuit? {
        guard let selectedCircuitID else { return nil }

        return availableCircuits.first {
            circuitIdentifier($0) == selectedCircuitID
        }
    }

    /// Circuit that is actually installed in the Canvas. During a 2.8-second
    /// transition selectedCircuitID already points to the target, while this
    /// remains on the old circuit until the geometry swap is complete.
    var displayedCircuit: FIACircuit? {
        guard let displayedCircuitID else { return nil }

        return availableCircuits.first {
            circuitIdentifier($0) == displayedCircuitID
        }
    }

    var selectedCircuitTitle: String {
        selectedCircuit?.metadata.circuit ?? "Circuit"
    }

    // ========================================================
    // MARK: - SESSION LAYOUT, PLAYBACK AND STANDINGS
    // ========================================================

    func upperHalfCircuitRect(in size: CGSize) -> CGRect {
        let top: CGFloat = circuitCommandsAreVisible ? min(76, size.height * 0.2) : 12
        let right: CGFloat = circuitCommandsAreVisible && selectedCircuitSession != nil ? 68 : 0
        return CGRect(
            x: 0, y: top,
            width: max(size.width - right, 80),
            height: max(size.height * 0.5 - top - 16, 1)
        )
    }

    func circuitSceneRect(in size: CGSize) -> CGRect {
        // Session paddock and overview share the same reserved camera rectangle.
        // Changing only the zoom avoids a full-width detour on open/close.
        if isPaddockExpanded, selectedCircuitSession == nil {
            return CGRect(origin: .zero, size: size)
        }
        if isCircuitInfoPresented, let circuitInfoSceneRect {
            return circuitInfoSceneRect
        }
        let top: CGFloat = circuitCommandsAreVisible ? min(76, size.height * 0.2) : 12
        let bottom: CGFloat = areCircuitControlsVisible
            ? (followedDriverNumber == nil ? min(120, size.height * 0.32) : min(205, size.height * 0.42))
            : (followedDriverNumber == nil ? 52 : min(140, size.height * 0.3))
        let right: CGFloat = circuitCommandsAreVisible && selectedCircuitSession != nil ? 68 : 0
        return CGRect(
            x: 0, y: top,
            width: max(size.width - right, 80),
            height: max(size.height - top - bottom, 80)
        )
    }

    var circuitCommandsAreVisible: Bool {
        selectedCircuitSession == nil || areCircuitControlsVisible
    }

}
