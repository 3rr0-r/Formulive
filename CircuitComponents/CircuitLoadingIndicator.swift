import SwiftUI
import Observation
import ThinkingOrbsKit

private let circuitOrbFadeDuration: Double = 0.22

/// Keep this host mounted and change isLoading so removal can finish fading.
struct CircuitLoadingIndicator: View {
    var diameter: CGFloat = 20
    var label: String = "Loading"
    var isLoading: Bool = true
    var domain: CircuitLoadDomain? = nil
    private var phase: CircuitLoadingPhase {
        CircuitTransferActivity.shared.phase(for: domain ?? CircuitLoadDomain.context(label))
    }
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            if isLoading {
                ThinkingOrb(state: phase == .downloading ? .searching : .solving, size: diameter < 32 ? .px20 : .px64,
                    theme: .dark, paused: scenePhase == .background, displaySize: Double(diameter))
                    .modifier(CircuitOrbFadeIn())
                    .transition(.opacity)
            }
        }
        .frame(width: diameter, height: diameter)
        .animation(.easeInOut(duration: circuitOrbFadeDuration), value: isLoading)
        .allowsHitTesting(false)
        .accessibilityLabel(CircuitL10n.text(phase.title) + " · " + CircuitL10n.text(label))
        .accessibilityHidden(!isLoading)
    }
}

/// Covers first mounting as well as subsequent insertions into a persistent host.
private struct CircuitOrbFadeIn: ViewModifier {
    @State private var appeared = false
    func body(content: Content) -> some View {
        content.opacity(appeared ? 1 : 0)
            .onAppear {
                withAnimation(.easeInOut(duration: circuitOrbFadeDuration)) { appeared = true }
            }
    }
}

struct CircuitLoadingStatus: View {
    let label: String
    var isLoading: Bool = true
    private var phase: CircuitLoadingPhase {
        CircuitTransferActivity.shared.phase(for: CircuitLoadDomain.context(label))
    }
    var body: some View {
        VStack(spacing: 0) {
            if isLoading {
                HStack(spacing: 10) {
                    CircuitLoadingIndicator(diameter: 20, label: label).accessibilityHidden(true)
                    Text(verbatim: CircuitL10n.text(phase.title)).font(.footnote).foregroundStyle(.secondary)
                }
                .transition(.opacity)
                .accessibilityElement(children: .combine)
            }
        }
        .animation(.easeInOut(duration: circuitOrbFadeDuration), value: isLoading)
    }
}

@MainActor
@Observable
final class CircuitSwitchPresentation {
    var targetID: String?
    var exitStartedAt: Date?
    var isLoading = false
    /// Fond du circuit visé : téléchargé et préparé pendant l'effacement du précédent.
    @ObservationIgnored var background: Task<CircuitPreparedMap, Error>?

    func reset() {
        background = nil
        targetID = nil
        exitStartedAt = nil
        isLoading = false
    }
}

/// Loading is shown only after the previous circuit has finished erasing.
struct CircuitSwitchCover: View {
    let presentation: CircuitSwitchPresentation
    let pageVisible: Bool

    var body: some View {
        let loading = pageVisible && presentation.isLoading
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea().opacity(loading ? 1 : 0)
            CircuitLoadingIndicator(diameter: 20, label: "Loading circuit", isLoading: loading)
                .padding(.leading, 16)
                .padding(.top, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: circuitOrbFadeDuration), value: loading)
        .allowsHitTesting(loading)
        .accessibilityHidden(!loading)
    }
}
