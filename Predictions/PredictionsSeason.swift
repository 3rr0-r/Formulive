//
//  PredictionsSeason.swift
//  Formulive
//
//  Pronostics de saison : un multiplicateur par catégorie (+0,04 par Grand Prix sans changement, max ×2),
//  mode avancé (top 3 à 5) pour les titres, score projeté.
//

import SwiftUI

struct PSeasonView: View {
    @Environment(PredictionsStore.self) private var store
    @State private var editing: PSeasonQ?

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack { PTitle("Season half"); Spacer(); PBadge(text: "PROJECTED", tint: PPalette.dim) }
                    if !store.seasonLive { PSoonText() }
                    else if store.state.seasonProjection == nil { Text("Pick your season answers.").font(.px(13, .regular)) }
                    else { Text("\(store.seasonShare * 100, specifier: "%.0f")% of max").font(.px(22)) }
                    Text("Computed as if today's standings were final. It becomes final after round \(PRoster.totalRounds).")
                        .font(.px(11, .regular)).foregroundStyle(PPalette.dim)
                }.pCard()

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 14, alignment: .top)], spacing: 14) {
                    ForEach(PSeasonQ.allCases) { q in card(q) }
                }
            }
            .frame(maxWidth: 860)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Season").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { q in PSeasonEditor(q: q) }
    }

    private func card(_ q: PSeasonQ) -> some View {
        let picks = store.seasonPicks(q)
        let mult = store.multiplier(q)
        return Button { editing = q } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: q.symbol).frame(width: 22)
                    Text(q.title).font(.px(15))
                    Spacer()
                }
                HStack(spacing: 6) {
                    if picks.isEmpty { Text("Choose…").font(.px(14)).foregroundStyle(PPalette.dim) }
                    ForEach(Array(picks.enumerated()), id: \.offset) { i, p in
                        HStack(spacing: 3) {
                            if picks.count > 1 { Text(verbatim: "\(i + 1)").font(.px(10)).foregroundStyle(PPalette.dim) }
                            if q.isTeam { teamTag(p) } else { PDriverTag(id: p) }
                        }
                    }
                }
                HStack {
                    Text(verbatim: String(format: "×%.2f", mult)).font(.px(18)).foregroundStyle(PPalette.warn)
                    Text("\(store.streak(q)) GP unchanged").font(.px(11, .regular)).foregroundStyle(PPalette.dim)
                    Spacer()
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.white.opacity(0.12))
                        Rectangle().fill(PPalette.warn).frame(width: geo.size.width * (mult - 1))
                    }
                }.frame(height: 8)
            }
            .pCard()
        }
        .buttonStyle(.plain)
    }

    private func teamTag(_ id: String) -> some View {
        HStack(spacing: 6) {
            Rectangle().fill(Color(pxHex: PRoster.team(id)?.hex ?? "888888")).frame(width: 5, height: 20)
            Text(verbatim: PRoster.team(id)?.name ?? id).font(.px(13))
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Color.white.opacity(0.1), in: PixelShape(notch: 3))
    }
}

struct PSeasonEditor: View {
    @Environment(PredictionsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let q: PSeasonQ
    @State private var picks: [String] = []
    @State private var choosing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if q.supportsAdvanced {
                        Text("Pick at least the champion. Add up to 4 more places: each exact extra place adds +20% to the category, a wrong one only loses its own bonus.")
                            .font(.px(12, .regular)).foregroundStyle(PPalette.dim)
                    }
                    Button { choosing = true } label: {
                        HStack {
                            Text(picks.isEmpty ? "Choose…" : "Edit picks").font(.px(14))
                            Spacer()
                            Image(systemName: "chevron.right")
                        }
                    }.buttonStyle(PButtonStyle(tint: PPalette.good, filled: false))
                    HStack {
                        ForEach(Array(picks.enumerated()), id: \.offset) { i, p in
                            VStack {
                                Text(verbatim: "P\(i + 1)").font(.px(10)).foregroundStyle(PPalette.dim)
                                Text(verbatim: q.isTeam ? (PRoster.team(p)?.name ?? p) : (PRoster.driver(p)?.code ?? p)).font(.px(13))
                            }.frame(maxWidth: .infinity).pCard()
                        }
                    }
                    Label("Changing this pick resets its multiplier (now ×\(store.multiplier(q), specifier: "%.2f")).",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.px(12, .regular)).foregroundStyle(PPalette.warn)
                        .opacity(picks != store.seasonPicks(q) ? 1 : 0.4)
                }
                .padding(16)
            }
            .navigationTitle(q.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await store.setSeason(q, picks: picks); dismiss() } }.disabled(picks.isEmpty)
                }
            }
            .background(PredictionsBackground(tint: .indigo))
            .sheet(isPresented: $choosing) {
                PPickSheet(title: q.title, items: q.isTeam ? PPickItem.teams : PPickItem.drivers, current: picks,
                           minCount: 1, maxCount: q.supportsAdvanced ? 5 : 1) { picks = $0 }
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear { picks = store.seasonPicks(q) }
    }
}
