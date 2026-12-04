import SwiftUI

/// Grille de départ en pixel-art : deux files, comme sur la piste. La pole est devant (à gauche, les voitures
/// roulant vers la gauche), les positions impaires dans sa file, les paires dans l'autre, décalées d'un cran.
struct HomeGridChart: View {
    let session: HomeSessionArchive.Session
    let serverURL: URL
    @Binding var bounds: CGRect?

    @Environment(\.openGrid3D) private var openGrid3D
    @Environment(\.displayScale) private var displayScale
    @Environment(\.appIsInnerScreen) private var inner
    @Environment(\.chartDismissTick) private var dismissTick
    @State private var entries: [HomeSessionArchive.GridEntry]?
    @State private var shown: [HomeSessionArchive.GridEntry] = []
    @State private var failed = false
    @State private var selectedID: Int?
    @State private var pose = HomeCarPose.right
    @State private var lastSelect = Date.distantPast

    /// Côté de la pole, vu depuis le pilote. Valeur du modèle 3D de l'app (pole à droite, P2 à gauche) :
    /// elle n'est pas vérifiée circuit par circuit (voir la fiche FIA « Starting Grid »).
    static let poleOnRight = true

    /// Deux fois la largeur du sprite en pixels physiques : net, et deux files de 12 places tiennent par bloc.
    private var carLength: CGFloat { 2 * 162 / displayScale * 1.02 }
    private var laneHeight: CGFloat { carLength * 50 / 162 + 18 }
    private let blockSize = 12
    private let blockGap: CGFloat = 44
    private let laneGap: CGFloat = 18
    /// Sur l'écran intérieur du Duo, la grille déborde sous la barre latérale (vide à droite du contenu).
    private var extra: CGFloat { inner ? 36 : 0 }
    private func blocks(_ count: Int) -> Int { max(1, (count + blockSize - 1) / blockSize) }
    private func height(_ count: Int) -> CGFloat {
        max(CGFloat(blocks(count)) * (2 * laneHeight + laneGap) + CGFloat(blocks(count) - 1) * blockGap,
            HomeDriverBubble.size.height + 8)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Grille de départ").font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    HomeHaptics.navigation()
                    openGrid3D(session.year ?? Calendar.current.component(.year, from: .now), session.sessionKey)
                } label: {
                    Label("Vue 3D", systemImage: "cube").font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.cyan)
            }
            if let entries {
                if entries.isEmpty {
                    Text("Grille de départ indisponible.").font(.footnote).foregroundStyle(.secondary)
                } else {
                    chart(entries)
                }
            } else if failed {
                Text("Grille de départ indisponible.").font(.footnote).foregroundStyle(.secondary)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 12)
        .task(id: session.sessionKey) {
            selectedID = nil
            if !shown.isEmpty {
                pose = .left
                do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
            }
            failed = false
            do {
                let loaded = try await HomeSessionArchive.startingGrid(for: session, serverURL: serverURL)
                if Task.isCancelled { return }
                var noAnimation = Transaction(animation: nil)
                noAnimation.disablesAnimations = true
                withTransaction(noAnimation) { entries = loaded; shown = loaded; pose = .right }
                try await Task.sleep(for: .milliseconds(80))
                pose = .parked
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onChange(of: dismissTick) {
            if Date().timeIntervalSince(lastSelect) > 0.25 { dismiss() }
        }
    }

    private func chart(_ entries: [HomeSessionArchive.GridEntry]) -> some View {
        GeometryReader { geometry in
            let length = carLength
            let lane = laneHeight
            let contentWidth = max(geometry.size.width + extra, length * 4)
            // Pas entre deux places d'un même bloc : un bloc occupe toute la largeur.
            let pitch = (contentWidth - length) / CGFloat(blockSize - 1)
            let total = height(entries.count)
            ScrollView(.horizontal) {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        let centre = centre(entry, length: length, lane: lane, pitch: pitch)
                        HomeRaceCar(colour: HomeLapTimesChart.teamColour(entry.teamColour) ?? .gray,
                                    number: entry.driverNumber, compound: nil,
                                    title: "P\(entry.position) · \(entry.code)", subtitle: "",
                                    width: length, selected: selectedID == entry.id, labelVisible: pose == .parked,
                                    labelDelay: 0.9 + Double(index % blockSize) * 0.04) {
                            lastSelect = Date()
                            withAnimation(.easeOut(duration: 0.2)) { selectedID = selectedID == entry.id ? nil : entry.id }
                        }
                        .frame(width: length * 1.4, height: lane)
                        .position(centre)
                        .offset(x: offset(centre.x, viewport: geometry.size.width, length: length))
                        .animation(pose == .right ? nil
                                   : pose == .left ? .easeIn(duration: 0.6).delay(Double(index) * 0.02)
                                   : .easeOut(duration: 0.9).delay(Double(index % blockSize) * 0.04), value: pose)
                        .zIndex(selectedID == entry.id ? 1 : 0)
                    }
                    if let entry = entries.first(where: { $0.id == selectedID }) {
                        HomeDriverBubble(
                            title: "P\(entry.position) · \(entry.name)", subtitle: entry.teamName ?? "",
                            stats: [("Grille", "P\(entry.position)")], tyre: nil)
                            .position(HomeDriverBubble.centre(
                                car: centre(entry, length: length, lane: lane, pitch: pitch), laneHeight: lane,
                                in: CGSize(width: contentWidth, height: total)))
                            .zIndex(5)
                            .onTapGesture { dismiss() }
                    }
                }
                .frame(width: contentWidth, height: total, alignment: .topLeading)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
        .frame(height: height(entries.count))
        .padding(.trailing, -extra)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(HomeFIADecisionPanel.swipeSpace)) } action: { bounds = $0 }
        .onDisappear { bounds = nil }
    }

    private func offset(_ x: CGFloat, viewport: CGFloat, length: CGFloat) -> CGFloat {
        switch pose {
        case .parked: 0
        case .left: -(x + length)
        case .right: viewport + extra - x + length
        }
    }

    private func dismiss() {
        guard selectedID != nil else { return }
        withAnimation(.easeOut(duration: 0.2)) { selectedID = nil }
    }

    /// Deux files par bloc de 12 : la pole dans sa file, la P2 dans l'autre, une place de plus en arrière.
    private func centre(_ entry: HomeSessionArchive.GridEntry, length: CGFloat, lane: CGFloat, pitch: CGFloat) -> CGPoint {
        let poleLane = Self.poleOnRight ? 0 : 1
        let row = entry.position.isMultiple(of: 2) ? 1 - poleLane : poleLane
        let block = (entry.position - 1) / blockSize
        let local = (entry.position - 1) % blockSize
        return CGPoint(x: length / 2 + CGFloat(local) * pitch,
                       y: CGFloat(block) * (2 * lane + laneGap + blockGap) + CGFloat(row) * (lane + laneGap) + lane / 2)
    }
}
