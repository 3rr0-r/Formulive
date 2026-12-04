//
//  PredictionsGP.swift
//  Formulive
//
//  Paris du Grand Prix : classements ordonnés (grille, arrivée), une seule validation pour tout le week-end,
//  puis paris précédents, amis et rivaux, tendances.
//

import SwiftUI

struct PGPView: View {
    @Environment(PredictionsStore.self) private var store
    @State private var editing: PQ?
    @State private var confirming = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let weekend = store.weekend { header(weekend) } else { unavailable }
                if let r = store.state.result {
                    HStack {
                        Text("Your score").font(.px(14))
                        Spacer()
                        Text(verbatim: "\(r.totalText) / \(r.max.formatted(.number.precision(.fractionLength(0...1))))")
                            .font(.px(20)).foregroundStyle(PPalette.good)
                    }.pCard(tint: PPalette.good)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 14, alignment: .top)], spacing: 14) {
                    ForEach(store.questions) { q in PQuestionCard(q: q, editing: $editing) }
                }
                if store.isValidated { PAfterValidation() }
            }
            .frame(maxWidth: 860)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Grand Prix").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { if store.canEdit { validateBar } }
        .sheet(item: $editing) { q in
            PPickSheet(title: q.title, items: PPickItem.drivers, current: store.answer(q), minCount: q.minPlaces,
                       maxCount: q.maxPlaces, riskyID: q.hasRisky ? store.riskyDriver : nil) { store.setAnswer(q, $0) }
        }
        .confirmationDialog("Validate all picks?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Lock my picks") { Task { await store.validateAll() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("You won't be able to change them. You will then see how others bet.") }
        .task { await store.loadWeekend() }
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(store.isLoading ? "Loading…" : "No Grand Prix available.").font(.px(14))
            if let m = store.message { Text(verbatim: m).font(.px(12, .regular)).foregroundStyle(PPalette.warn) }
            Button("Try again") { Task { await store.refresh() } }.buttonStyle(PButtonStyle(filled: false))
        }.pCard()
    }

    private func header(_ weekend: PWeekend) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(verbatim: "\(weekend.flag) \(weekend.name)".trimmingCharacters(in: .whitespaces)).font(.px(20))
                Spacer()
                if weekend.sprint { PBadge(text: "SPRINT", tint: .orange) }
            }
            HStack {
                Text(store.hasResult ? "Final" : (store.isLocked ? "Locked" : "Lock in")).font(.px(12, .regular)).foregroundStyle(PPalette.dim)
                if !store.isLocked { PCountdown(date: store.lockDate) }
                Spacer()
                Text("Round \(weekend.round)").font(.px(12, .regular)).foregroundStyle(PPalette.dim)
            }
            if let m = store.message { Text(verbatim: m).font(.px(11, .regular)).foregroundStyle(PPalette.warn) }
            Text("Fill in the minimum required for each question. Every extra place you add can earn more points.")
                .font(.px(11, .regular)).foregroundStyle(PPalette.dim)
        }
        .pCard()
    }

    private var validateBar: some View {
        VStack(spacing: 6) {
            if !store.allComplete {
                Text("\(store.completeCount)/\(store.questions.count) questions answered").font(.px(11, .regular)).foregroundStyle(PPalette.warn)
            }
            Button { confirming = true } label: { Label("Validate all picks", systemImage: "lock").frame(maxWidth: .infinity) }
                .buttonStyle(PButtonStyle())
                .disabled(!store.allComplete).opacity(store.allComplete ? 1 : 0.4)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }
}

/// Réponse en pastilles ; les classements longs sont tronqués à 5 places.
struct PAnswerSummary: View {
    let q: PQ
    let answer: [String]
    var riskyID: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if answer.isEmpty { Text("Choose…").font(.px(14)).foregroundStyle(PPalette.dim) }
                ForEach(Array(answer.prefix(q.isOrdered ? 5 : 1).enumerated()), id: \.element) { i, id in
                    if q.isYesNo {
                        Text(id == "yes" ? "Yes" : "No").font(.px(14))
                    } else {
                        HStack(spacing: 3) {
                            if q.isOrdered { Text(verbatim: "P\(i + 1)").font(.px(10)).foregroundStyle(PPalette.dim) }
                            PDriverTag(id: id, risky: id == riskyID)
                        }
                    }
                }
                if q.isOrdered, answer.count > 5 { Text(verbatim: "+\(answer.count - 5)").font(.px(12)).foregroundStyle(PPalette.dim) }
            }
        }
    }
}

struct PQuestionCard: View {
    @Environment(PredictionsStore.self) private var store
    let q: PQ
    @Binding var editing: PQ?

    var body: some View {
        let answer = store.answer(q)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: q.symbol).frame(width: 22)
                Text(q.title).font(.px(15))
                Spacer()
                Text("up to \(q.maxPoints) pts").font(.px(11)).foregroundStyle(PPalette.warn)
            }
            if q.isYesNo {
                HStack(spacing: 8) {
                    ForEach(["yes", "no"], id: \.self) { v in
                        Button { store.setAnswer(q, [v]) } label: { Text(v == "yes" ? "Yes" : "No").frame(maxWidth: .infinity) }
                            .buttonStyle(PButtonStyle(tint: PPalette.good, filled: answer == [v]))
                            .disabled(!store.canEdit)
                    }
                }
            } else {
                Button { editing = q } label: {
                    HStack(spacing: 6) {
                        PAnswerSummary(q: q, answer: answer, riskyID: q.hasRisky ? store.riskyDriver : nil)
                        if store.canEdit { Image(systemName: "chevron.right").foregroundStyle(PPalette.dim) }
                    }
                    .frame(minHeight: 40).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(!store.canEdit)
                if q.isOrdered, store.canEdit {
                    Text(answer.count >= q.minPlaces ? "\(answer.count) places" : "\(answer.count)/\(q.minPlaces) places minimum")
                        .font(.px(11, .regular)).foregroundStyle(answer.count >= q.minPlaces ? PPalette.dim : PPalette.warn)
                }
            }
            if let r = store.state.result { resultRow(r) } else if store.isLocked && !store.isValidated {
                Text(store.isCarried(q) ? "Default: same as last Grand Prix" : "No pick: 0 pts").font(.px(12, .regular)).foregroundStyle(PPalette.warn)
            }
        }
        .pCard(tint: store.isValidated ? PPalette.good.opacity(0.7) : PPalette.edge)
    }

    private func resultRow(_ r: PResult) -> some View {
        let pts = r.earned[q.rawValue] ?? 0
        return HStack {
            Text("Result").font(.px(11, .regular)).foregroundStyle(PPalette.dim)
            ForEach(Array((r.answers[q.rawValue] ?? []).prefix(q.isOrdered ? 3 : 1)), id: \.self) { a in
                if q.isYesNo { Text(a == "yes" ? "Yes" : "No").font(.px(13)) } else { PDriverTag(id: a) }
            }
            Spacer()
            Text(verbatim: "+\(pts)").font(.px(15)).foregroundStyle(pts > 0 ? PPalette.good : PPalette.dim)
        }
    }
}

/// Visible une fois ses paris validés : meilleurs paris précédents, rivaux (après le verrou), tendances. Tout vient du serveur.
struct PAfterValidation: View {
    @Environment(PredictionsStore.self) private var store

    var body: some View {
        VStack(spacing: 14) {
            if !store.bestBets.isEmpty { previousBest }
            if !store.rivals.isEmpty { rivals }
            if !store.trends.isEmpty { trends }
        }
        .task { await store.loadAfterValidation() }
    }

    private var previousBest: some View {
        VStack(alignment: .leading, spacing: 8) {
            PTitle("Previous best bets")
            ForEach(store.bestBets, id: \.userId) { bet in
                HStack(spacing: 8) {
                    PHelmetAvatar(helmet: PHelmet(bet.helmet), size: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: bet.username).font(.px(13))
                        Text(verbatim: "\(bet.score.formatted(.number.precision(.fractionLength(0...1)))) pts").font(.px(11)).foregroundStyle(PPalette.warn)
                    }
                    Spacer()
                    ForEach(bet.finish.prefix(3), id: \.self) { PDriverTag(id: $0) }
                }
            }
        }.pCard()
    }

    private var rivals: some View {
        VStack(alignment: .leading, spacing: 8) {
            PTitle("Friends and rivals · race finish")
            let mine = Array(store.answer(.finish).prefix(3))
            HStack {
                Text("You").font(.px(12)).foregroundStyle(PPalette.good)
                Spacer()
                ForEach(mine, id: \.self) { PDriverTag(id: $0, risky: $0 == store.riskyDriver) }
            }
            ForEach(store.rivals) { r in
                HStack(spacing: 8) {
                    PHelmetAvatar(helmet: r.helmet, size: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(verbatim: r.name).font(.px(13)).lineLimit(1)
                            if r.isFriend { Image(systemName: "person.2.fill").font(.system(size: 10)).foregroundStyle(PPalette.good) }
                        }
                        Text(verbatim: String(format: "%@%@%.1f", r.rank.map { "#\($0) · " } ?? "", r.gap >= 0 ? "+" : "", r.gap))
                            .font(.px(10, .regular)).foregroundStyle(r.gap >= 0 ? PPalette.warn : PPalette.good)
                    }
                    Spacer()
                    ForEach(r.picks, id: \.self) { PDriverTag(id: $0) }
                }
            }
            Text("Gap in points: positive means they are ahead of you.").font(.px(10, .regular)).foregroundStyle(PPalette.dim)
        }.pCard()
    }

    private var trends: some View {
        VStack(alignment: .leading, spacing: 10) {
            PTitle("Most picked")
            ForEach([PQ.grid, .finish].filter { !store.crowd($0).isEmpty }, id: \.self) { q in
                VStack(alignment: .leading, spacing: 4) {
                    Text(q.title).font(.px(11)).foregroundStyle(PPalette.dim)
                    ForEach(store.crowd(q), id: \.0) { id, pct in
                        HStack {
                            Text(verbatim: PRoster.driver(id)?.code ?? id).font(.px(12)).frame(width: 52, alignment: .leading)
                            GeometryReader { geo in
                                Rectangle().fill(PPalette.good.opacity(0.7)).frame(width: geo.size.width * Double(min(pct, 100)) / 100)
                            }.frame(height: 8)
                            Text(verbatim: "\(pct)%").font(.px(11)).frame(width: 40, alignment: .trailing)
                        }
                    }
                }
            }
        }.pCard()
    }
}
