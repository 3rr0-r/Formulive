import SwiftUI

/// Résultats en pixel-art : une voiture par pilote, aux couleurs de l'écurie, numéro peint sur le carénage,
/// bande de la couleur de la gomme sur les pneus. Axe horizontal = meilleur tour (le plus rapide à gauche).
///
/// Échelle : les 80 % de gauche couvrent le meilleur temps jusqu'à 107 % de celui-ci (100 % si tous les pilotes
/// y tiennent) ; les voitures plus lentes se répartissent à intervalle régulier dans les 20 % restants.
/// Dès que l'on zoome, l'échelle devient proportionnelle.
struct HomeResultsRaceChart: View {
    let rows: [HomeSessionArchive.Row]
    @Binding var bounds: CGRect?

    @State private var zoom: CGFloat = 1
    @State private var zoomAtStart: CGFloat?
    @State private var selectedID: Int?
    @State private var shown: [HomeSessionArchive.Row] = []
    @State private var pose = HomeCarPose.right
    @State private var lastSelect = Date.distantPast
    @Environment(\.chartDismissTick) private var dismissTick

    private let carWidth: CGFloat = 108
    private var carHeight: CGFloat { carWidth * 50 / 162 }
    private let labelHeight: CGFloat = 18
    private let axisHeight: CGFloat = 26
    /// Marge à gauche pour la ligne d'arrivée.
    private let lead: CGFloat = 16
    private let maxZoom: CGFloat = 8
    private let mainShare: CGFloat = 0.8
    private let limitRatio = 1.07

    private struct Entry: Identifiable {
        let row: HomeSessionArchive.Row
        let time: Double
        var id: Int { row.id }
    }

    private var entries: [Entry] {
        shown.compactMap { row in row.best?.lapDuration.map { Entry(row: row, time: $0) } }
            .sorted { $0.time < $1.time }
    }

    private var lanes: Int { min(5, max(1, entries.count)) }
    private var laneHeight: CGFloat { carHeight + labelHeight }
    private var signature: [String] { rows.map { "\($0.id)|\($0.best?.lapDuration ?? 0)" } }
    private var chartHeight: CGFloat {
        max(CGFloat(lanes) * laneHeight + axisHeight, HomeDriverBubble.size.height + 16)
    }

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geometry in
                let list = entries
                let width = geometry.size.width * zoom
                let scale = Scale(list: list, width: width, carWidth: carWidth, lead: lead, partitioned: zoom <= 1.001,
                                  limitRatio: limitRatio, mainShare: mainShare)
                let slots = place(list, scale: scale)
                ScrollView(.horizontal) {
                    ZStack(alignment: .topLeading) {
                        strips(width: width)
                        finishLine(height: chartHeight - axisHeight)
                        axis(scale, list: list, top: chartHeight - axisHeight)
                        ForEach(Array(list.enumerated()), id: \.element.id) { index, entry in
                            let slot = slots[index]
                            car(entry, rank: index + 1, index: index)
                                .frame(width: carWidth, height: laneHeight)
                                .position(x: slot.x, y: CGFloat(slot.lane) * laneHeight + laneHeight / 2)
                                .offset(x: offset(for: slot.x, viewport: geometry.size.width))
                                .animation(pose == .right ? nil
                                           : pose == .left ? .easeIn(duration: 0.6).delay(Double(index) * 0.03)
                                           : .easeOut(duration: 0.9).delay(Double(index) * 0.05), value: pose)
                                .zIndex(selectedID == entry.id ? 1 : 0)
                        }
                        if let index = list.firstIndex(where: { $0.id == selectedID }) {
                            let slot = slots[index]
                            bubble(list[index], rank: index + 1, list: list)
                                .position(HomeDriverBubble.centre(
                                    car: CGPoint(x: slot.x, y: CGFloat(slot.lane) * laneHeight + laneHeight / 2),
                                    laneHeight: laneHeight, in: CGSize(width: width, height: chartHeight)))
                                .zIndex(5)
                                .transition(.opacity)
                        }
                    }
                    .frame(width: width, height: chartHeight, alignment: .topLeading)
                }
                .scrollIndicators(.hidden)
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { value in
                        let start = zoomAtStart ?? zoom
                        zoomAtStart = start
                        zoom = min(maxZoom, max(1, start * value.magnification))
                    }
                    .onEnded { _ in zoomAtStart = nil })
                .onTapGesture(count: 2) {
                    withAnimation(.easeInOut(duration: 0.25)) { zoom = zoom > 1.5 ? 1 : 3 }
                }
            }
            .frame(height: chartHeight)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(HomeFIADecisionPanel.swipeSpace)) } action: {
                bounds = $0
            }
            .onDisappear { bounds = nil }
        }
        // Les voitures arrivent de la droite, la P1 d'abord, et s'arrêtent à leur temps ; quand la session
        // change, celles qui sont là repartent vers la gauche avant que les suivantes n'arrivent.
        .task(id: signature) {
            selectedID = nil
            if !shown.isEmpty {
                pose = .left
                do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
            }
            var noAnimation = Transaction(animation: nil)
            noAnimation.disablesAnimations = true
            withTransaction(noAnimation) { shown = rows; pose = .right }
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            pose = .parked
        }
        .onChange(of: dismissTick) {
            if Date().timeIntervalSince(lastSelect) > 0.25 { dismiss() }
        }
    }

    private func offset(for x: CGFloat, viewport: CGFloat) -> CGFloat {
        switch pose {
        case .parked: 0
        case .left: -(x + carWidth)
        case .right: viewport - x + carWidth
        }
    }

    private func dismiss() {
        guard selectedID != nil else { return }
        withAnimation(.easeOut(duration: 0.2)) { selectedID = nil }
    }

    /// Abscisse d'un temps : échelle découpée (80 % proportionnels, 20 % répartis) ou proportionnelle.
    private struct Scale {
        let first: Double
        let limit: Double
        let last: Double
        let width: CGFloat
        let carWidth: CGFloat
        let partitioned: Bool
        let mainShare: CGFloat
        let slowCount: Int
        let lead: CGFloat

        init(list: [Entry], width: CGFloat, carWidth: CGFloat, lead: CGFloat, partitioned: Bool,
             limitRatio: Double, mainShare: CGFloat) {
            self.lead = lead
            first = list.first?.time ?? 0
            last = max(list.last?.time ?? 0, first + 0.001)
            limit = first * limitRatio
            self.width = width
            self.carWidth = carWidth
            let slow = list.filter { $0.time > (list.first?.time ?? 0) * limitRatio }.count
            slowCount = slow
            self.partitioned = partitioned && slow > 0
            self.mainShare = mainShare
        }

        var span: CGFloat { max(1, width - carWidth - lead) }
        /// Part de l'axe couverte par l'échelle proportionnelle.
        var mainSpan: CGFloat { partitioned ? span * mainShare : span }
        var scaleEnd: Double { partitioned ? max(first + 0.001, limit) : last }

        func x(time: Double, slowRank: Int) -> CGFloat {
            if partitioned, time > limit {
                return lead + carWidth / 2 + mainSpan + CGFloat(slowRank) / CGFloat(slowCount) * (span - mainSpan)
            }
            return lead + carWidth / 2 + CGFloat((time - first) / (scaleEnd - first)) * mainSpan
        }
    }

    /// Couloir en alternance (rang % couloirs) ; un autre couloir libre si celui-ci est occupé.
    private func place(_ list: [Entry], scale: Scale) -> [(x: CGFloat, lane: Int)] {
        var ends = Array(repeating: -CGFloat.infinity, count: lanes)
        var slots: [(CGFloat, Int)] = []
        var slowRank = 0
        for (index, entry) in list.enumerated() {
            if scale.partitioned, entry.time > scale.limit { slowRank += 1 }
            let x = scale.x(time: entry.time, slowRank: slowRank)
            let order = (0..<lanes).map { (index + $0) % lanes }
            let lane = order.first { x - ends[$0] >= carWidth * 0.9 } ?? order.min { ends[$0] < ends[$1] }!
            ends[lane] = x
            slots.append((x, lane))
        }
        return slots
    }

    /// Bandes de piste très discrètes sous chaque couloir : donnent un sol aux voitures sans refaire un panneau.
    private func strips(width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(0..<lanes, id: \.self) { lane in
                Capsule()
                    .fill(LinearGradient(colors: [.white.opacity(0.07), .white.opacity(0.02)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: width, height: carHeight * 0.72)
                    .offset(y: CGFloat(lane) * laneHeight + carHeight * 0.34)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func car(_ entry: Entry, rank: Int, index: Int) -> some View {
        HomeRaceCar(colour: HomeLapTimesChart.teamColour(entry.row.teamColour) ?? .gray, number: entry.row.id,
                    compound: entry.row.compound, title: "\(rank) · \(entry.row.code)",
                    subtitle: HomeSessionArchive.formatted(entry.time), width: carWidth,
                    selected: selectedID == entry.id, labelVisible: pose == .parked,
                    labelDelay: 0.9 + Double(index) * 0.05) {
            lastSelect = Date()
            withAnimation(.easeOut(duration: 0.2)) { selectedID = selectedID == entry.id ? nil : entry.id }
        }
    }

    private func bubble(_ entry: Entry, rank: Int, list: [Entry]) -> some View {
        let row = entry.row
        let first = list.first?.time ?? entry.time
        func sector(_ value: Double?) -> String { value.map { String(format: "%.3f", $0) } ?? "—" }
        return HomeDriverBubble(
            title: "\(rank) · \(row.name)", subtitle: row.teamName ?? "",
            stats: [("Tour", row.best.map { "\($0.lapNumber)" } ?? "—"),
                    ("Temps", HomeSessionArchive.formatted(entry.time)),
                    ("Écart", entry.time == first ? "—" : String(format: "+%.3f", entry.time - first)),
                    ("S1", sector(row.best?.durationSector1)), ("S2", sector(row.best?.durationSector2)),
                    ("S3", sector(row.best?.durationSector3))],
            tyre: row.compound)
            .onTapGesture { dismiss() }
    }

    /// Ligne d'arrivée à damier, aussi discrète que les bandes de piste.
    private func finishLine(height: CGFloat) -> some View {
        Canvas { context, size in
            let square: CGFloat = 4
            for row in 0..<Int(size.height / square) {
                for column in 0..<2 where (row + column).isMultiple(of: 2) {
                    context.fill(Path(CGRect(x: 2 + CGFloat(column) * square, y: CGFloat(row) * square,
                                             width: square, height: square)), with: .color(.white.opacity(0.14)))
                }
            }
        }
        .frame(width: 12, height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func axis(_ scale: Scale, list: [Entry], top: CGFloat) -> some View {
        let ticks = max(4, Int(scale.mainSpan / 140))
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(.white.opacity(0.25)).frame(width: scale.mainSpan, height: 1)
                .offset(x: scale.lead + carWidth / 2, y: top + 4)
            ForEach(0...ticks, id: \.self) { tick in
                let fraction = CGFloat(tick) / CGFloat(ticks)
                Text(HomeSessionArchive.formatted(scale.first + Double(fraction) * (scale.scaleEnd - scale.first)))
                    .font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                    .position(x: scale.lead + carWidth / 2 + fraction * scale.mainSpan, y: top + 16)
            }
            if scale.partitioned {
                // Au-delà de 107 % : l'axe n'est plus proportionnel, il devient pointillé, un point par voiture.
                Path { path in
                    path.move(to: CGPoint(x: scale.lead + carWidth / 2 + scale.mainSpan, y: top + 4.5))
                    path.addLine(to: CGPoint(x: scale.lead + carWidth / 2 + scale.span, y: top + 4.5))
                }
                .stroke(.white.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [2, 5]))
                let slow = list.filter { $0.time > scale.limit }
                ForEach(Array(slow.enumerated()), id: \.element.id) { rank, entry in
                    Circle().fill(.white.opacity(0.55)).frame(width: 5, height: 5)
                        .position(x: scale.x(time: entry.time, slowRank: rank + 1), y: top + 4.5)
                }
                Text("⋯ > 107 %").font(.system(size: 10)).foregroundStyle(.secondary)
                    .position(x: scale.lead + carWidth / 2 + scale.mainSpan + (scale.span - scale.mainSpan) / 2, y: top + 16)
            }
        }
        .accessibilityHidden(true)
    }
}
