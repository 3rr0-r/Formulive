//
//  PredictionsGroupScreens.swift
//  Formulive
//
//  Groupes privés : liste, création, entrée par code, classement du groupe et outils du propriétaire.
//  Les réponses propres à un groupe (GET/PUT /v1/groups/<id>/answers) ne sont pas encore dans l'application.
//

import SwiftUI

struct PGroupsView: View {
    @Environment(PredictionsStore.self) private var store
    @State private var showCreate = false
    @State private var code = ""
    @State private var notice: LocalizedStringKey?

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    PTitle("My groups")
                    if store.state.groupList.isEmpty {
                        Text("No group yet.").font(.px(12, .regular)).foregroundStyle(PPalette.dim)
                    }
                    ForEach(store.state.groupList) { g in
                        PLink(value: PRoute.group(g.id)) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: g.name).font(.px(14))
                                    if g.isOwner { PBadge(text: "OWNER") }
                                }
                                Spacer()
                                Text(verbatim: "\(g.memberCount)/\(g.maxMembers)").font(.px(12)).foregroundStyle(PPalette.dim)
                                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(PPalette.dim)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).pCard()

                VStack(alignment: .leading, spacing: 10) {
                    PTitle("Join with a code")
                    HStack(spacing: 8) {
                        TextField("CODE", text: $code).font(.px(16)).autocorrectionDisabled().textInputAutocapitalization(.characters)
                            .onChange(of: code) { _, new in code = String(new.uppercased().prefix(6)) }
                            .padding(10).background(Color.white.opacity(0.08), in: PixelShape(notch: 3))
                        Button { join() } label: { Text("Join") }
                            .buttonStyle(PButtonStyle()).disabled(code.count != 6).opacity(code.count == 6 ? 1 : 0.4)
                    }
                    if let notice { Text(notice).font(.px(11, .regular)).foregroundStyle(PPalette.good) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).pCard()

                Button { showCreate = true } label: { Text("Create a group").frame(maxWidth: .infinity) }.buttonStyle(PButtonStyle())
                if let message = store.message { Text(verbatim: message).font(.px(12, .regular)).foregroundStyle(.red) }
            }
            .frame(maxWidth: 700).padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity)
        }
        .navigationTitle("Groups").navigationBarTitleDisplayMode(.inline)
        .task { store.message = nil; await store.loadGroups() }
        .sheet(isPresented: $showCreate) { PGroupCreateView() }
    }

    private func join() {
        store.message = nil; notice = nil
        Task {
            guard let member = await store.joinGroup(code: code) else { return }
            code = ""
            notice = member ? "You joined the group." : "Request sent. The owner has to approve it."
        }
    }
}

/// Feuille de création : nom, validation des demandes, questions du groupe (Grand Prix et saison).
struct PGroupCreateView: View {
    @Environment(PredictionsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var approve = false
    @State private var gp: Set<String> = Set(PQ.allCases.filter { !$0.rawValue.hasPrefix("sprint") }.map(\.rawValue))
    @State private var season: Set<String> = Set(PSeasonQ.allCases.map(\.rawValue))
    @State private var busy = false

    private var valid: Bool { (3...24).contains(name.trimmingCharacters(in: .whitespaces).count) && (!gp.isEmpty || !season.isEmpty) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PTitle("Create a group")
                TextField("Group name", text: $name).font(.px(16)).padding(10).background(Color.white.opacity(0.08), in: PixelShape(notch: 3))
                Toggle(isOn: $approve) { Text("Approve join requests").font(.px(13)) }.tint(PPalette.good)
                PTitle("Grand Prix questions")
                ForEach(PQ.allCases) { q in toggleRow(q.title, id: q.rawValue, set: $gp) }
                PTitle("Season questions")
                ForEach(PSeasonQ.allCases) { q in toggleRow(q.title, id: q.rawValue, set: $season) }
                Text("Up to 5 players. The group ranking only counts the questions you pick.").font(.px(11, .regular)).foregroundStyle(PPalette.dim)
                if let message = store.message { Text(verbatim: message).font(.px(12, .regular)).foregroundStyle(.red) }
                Button { create() } label: { Text("Create").frame(maxWidth: .infinity) }
                    .buttonStyle(PButtonStyle()).disabled(!valid || busy).opacity(valid && !busy ? 1 : 0.4)
                Button("Cancel") { dismiss() }.buttonStyle(PButtonStyle(tint: PPalette.dim, filled: false))
            }
            .frame(maxWidth: 520).padding(20).frame(maxWidth: .infinity)
        }
        .background(PredictionsBackground(tint: Color(pxHex: store.state.helmet.shell)))
        .environment(\.colorScheme, .dark)
        .onAppear { store.message = nil }
    }

    private func toggleRow(_ title: LocalizedStringKey, id: String, set: Binding<Set<String>>) -> some View {
        Button {
            if set.wrappedValue.contains(id) { set.wrappedValue.remove(id) } else { set.wrappedValue.insert(id) }
        } label: {
            HStack {
                Image(systemName: set.wrappedValue.contains(id) ? "checkmark.square.fill" : "square")
                    .foregroundStyle(set.wrappedValue.contains(id) ? PPalette.good : PPalette.dim)
                Text(title).font(.px(13)).foregroundStyle(PPalette.ink)
                Spacer()
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func create() {
        busy = true
        store.message = nil
        Task {
            defer { busy = false }
            if await store.createGroup(name: name.trimmingCharacters(in: .whitespaces), season: season.sorted(), gp: gp.sorted(), approveJoins: approve) != nil {
                dismiss()
            }
        }
    }
}

struct PGroupDetailView: View {
    @Environment(PredictionsStore.self) private var store
    @Environment(\.pPop) private var pop
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var rename = ""
    @State private var confirmLeave = false
    @State private var answering = false

    private var detail: GameGroupDetail? { store.state.groupDetails[id] }
    private var isOwner: Bool { detail.map { $0.group.ownerId == store.state.userId } ?? false }

    var body: some View {
        ScrollView {
            if let d = detail {
                VStack(spacing: 14) {
                    header(d)
                    ranking(d)
                    questions(d)
                    if isOwner { ownerTools(d) }
                    Button { confirmLeave = true } label: { Text("Leave the group").frame(maxWidth: .infinity) }
                        .buttonStyle(PButtonStyle(tint: .red, filled: false))
                    if let message = store.message { Text(verbatim: message).font(.px(12, .regular)).foregroundStyle(.red) }
                }
                .frame(maxWidth: 700).padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity)
            } else {
                Text(verbatim: store.message ?? "…").font(.px(12, .regular)).foregroundStyle(PPalette.dim).padding(24)
            }
        }
        .navigationTitle(detail?.group.name ?? "").navigationBarTitleDisplayMode(.inline)
        .task { store.message = nil; await store.loadGroup(id) }
        .sheet(isPresented: $answering) { if let d = detail { PGroupAnswersView(group: d.group) } }
        .confirmationDialog("Leave this group?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave", role: .destructive) {
                Task { if await store.leaveGroup(id) { if let pop { pop() } else { dismiss() } } }
            }
        }
    }

    private func header(_ d: GameGroupDetail) -> some View {
        VStack(spacing: 8) {
            Text(verbatim: d.group.name).font(.px(20))
            Text("Invite code").font(.px(10, .regular)).foregroundStyle(PPalette.dim)
            Text(verbatim: d.group.code).font(.px(28)).tracking(4).foregroundStyle(PPalette.good).textSelection(.enabled)
            Text(verbatim: "\(d.members.count)/\(d.group.maxMembers)").font(.px(12)).foregroundStyle(PPalette.dim)
            ShareLink(item: String(localized: "Join my Formulive group with the code \(d.group.code)")) {
                Label("Share the code", systemImage: "square.and.arrow.up").font(.px(12))
            }
        }.frame(maxWidth: .infinity).pCard()
    }

    private func ranking(_ d: GameGroupDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PTitle("Group ranking")
            let rows = d.ranking.map { row -> PRankRow in var r = PRankRow(row); r.isMe = r.isMe || r.id == store.state.userId; return r }
            if rows.isEmpty { Text("No score yet.").font(.px(12, .regular)).foregroundStyle(PPalette.dim) }
            VStack(spacing: 2) { ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in PRankRowLink(index: i, row: row) } }
        }.frame(maxWidth: .infinity, alignment: .leading).pCard()
    }

    private func questions(_ d: GameGroupDetail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            PTitle("Questions counted")
            let ids = d.group.gpQuestions + d.group.seasonQuestions
            if ids.isEmpty { Text("All questions count.").font(.px(11, .regular)).foregroundStyle(PPalette.dim) }
            Text(ids.map { id in PQ(rawValue: id).map { PGroupQuestion.name($0.rawValue) } ?? PGroupQuestion.name(id) }.joined(separator: " · "))
                .font(.px(11, .regular)).foregroundStyle(PPalette.dim)
            if !d.group.gpQuestions.isEmpty {
                Button { answering = true } label: { Text("My answers for this group").frame(maxWidth: .infinity) }
                    .buttonStyle(PButtonStyle(filled: false))
            }
        }.frame(maxWidth: .infinity, alignment: .leading).pCard()
    }

    @ViewBuilder private func ownerTools(_ d: GameGroupDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            PTitle("Owner tools")
            HStack(spacing: 8) {
                TextField("New name", text: $rename).font(.px(14)).padding(8).background(Color.white.opacity(0.08), in: PixelShape(notch: 3))
                Button("Rename") { Task { await store.updateGroup(id, name: rename.trimmingCharacters(in: .whitespaces)); rename = "" } }
                    .buttonStyle(PButtonStyle()).disabled(rename.trimmingCharacters(in: .whitespaces).count < 3)
                    .opacity(rename.trimmingCharacters(in: .whitespaces).count < 3 ? 0.4 : 1)
            }
            Toggle(isOn: Binding(get: { d.group.approveJoins }, set: { v in Task { await store.updateGroup(id, approveJoins: v) } })) {
                Text("Approve join requests").font(.px(13))
            }.tint(PPalette.good)
            Button { Task { await store.regenerateGroupCode(id) } } label: { Text("New invite code").frame(maxWidth: .infinity) }
                .buttonStyle(PButtonStyle(tint: PPalette.warn, filled: false))
        }.frame(maxWidth: .infinity, alignment: .leading).pCard()

        if !d.pendingRequests.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                PTitle("Join requests")
                ForEach(d.pendingRequests, id: \.userId) { person in
                    HStack {
                        PHelmetAvatar(helmet: PHelmet(person.helmet), size: 26)
                        Text(verbatim: person.username).font(.px(13))
                        Spacer()
                        Button("Accept") { Task { await store.resolveGroupRequest(id, user: person.userId, approve: true) } }.buttonStyle(PButtonStyle())
                        Button("Decline") { Task { await store.resolveGroupRequest(id, user: person.userId, approve: false) } }
                            .buttonStyle(PButtonStyle(tint: .red, filled: false))
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).pCard()
        }

        let others = d.members.filter { $0.userId != store.state.userId }
        if !others.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                PTitle("Members")
                ForEach(others, id: \.userId) { m in
                    HStack {
                        PHelmetAvatar(helmet: PHelmet(m.helmet), size: 26)
                        Text(verbatim: m.username).font(.px(13))
                        Spacer()
                        Button("Remove") { Task { await store.removeGroupMember(id, user: m.userId, ban: false) } }
                            .buttonStyle(PButtonStyle(tint: PPalette.warn, filled: false))
                        Button("Ban") { Task { await store.removeGroupMember(id, user: m.userId, ban: true) } }
                            .buttonStyle(PButtonStyle(tint: .red, filled: false))
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).pCard()
        }

        if !d.bans.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                PTitle("Banned")
                ForEach(d.bans, id: \.userId) { person in
                    HStack {
                        Text(verbatim: person.username).font(.px(13))
                        Spacer()
                        Button("Unban") { Task { await store.unbanGroupMember(id, user: person.userId) } }
                            .buttonStyle(PButtonStyle(tint: PPalette.good, filled: false))
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).pCard()
        }
    }
}


enum PGroupQuestion {
    /// Plain English name of a question id (Grand Prix or season).
    static func name(_ id: String) -> String {
        switch id {
        case "grid": "Starting grid"
        case "finish": "Race finish"
        case "fastestLap": "Fastest lap"
        case "driverOfDay": "Driver of the day"
        case "firstRetirement": "First retirement"
        case "safetyCar": "Safety car"
        case "sprintGrid": "Sprint grid"
        case "sprintFinish": "Sprint finish"
        case "champDriver": "Drivers' champion"
        case "champTeam": "Constructors' champion"
        case "mostWins": "Most wins"
        case "mostPoles": "Most poles"
        case "mostRetirements": "Most retirements"
        case "mostPenalties": "Most penalties"
        default: id
        }
    }
}

/// Answers kept for one group and one Grand Prix (`/v1/groups/<id>/answers`). They start as a copy of the global ones.
struct PGroupAnswersView: View {
    @Environment(PredictionsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let group: GameGroupDetail.Group
    @State private var answers: [String: [String]] = [:]
    @State private var editing: PQ?
    @State private var loaded = false
    @State private var error: String?

    private var round: Int? { store.weekend?.round }
    private var questions: [PQ] { group.gpQuestions.compactMap(PQ.init(rawValue:)).filter { store.questions.contains($0) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if !store.canEdit {
                        Text("Picks are locked for this Grand Prix.").font(.px(12, .regular)).foregroundStyle(PPalette.warn)
                    }
                    if questions.isEmpty && loaded { Text("No Grand Prix question to answer.").font(.px(12, .regular)).foregroundStyle(PPalette.dim) }
                    ForEach(questions) { q in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack { Image(systemName: q.symbol).frame(width: 22); Text(q.title).font(.px(15)); Spacer() }
                            if q.isYesNo {
                                HStack(spacing: 8) {
                                    ForEach(["yes", "no"], id: \.self) { v in
                                        Button { save(q, [v]) } label: { Text(v == "yes" ? "Yes" : "No").frame(maxWidth: .infinity) }
                                            .buttonStyle(PButtonStyle(tint: PPalette.good, filled: answers[q.rawValue] == [v])).disabled(!store.canEdit)
                                    }
                                }
                            } else {
                                Button { editing = q } label: { PAnswerSummary(q: q, answer: answers[q.rawValue] ?? []).frame(minHeight: 40).contentShape(Rectangle()) }
                                    .buttonStyle(.plain).disabled(!store.canEdit)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).pCard()
                    }
                    if let error { Text(verbatim: error).font(.px(12, .regular)).foregroundStyle(.red) }
                }
                .frame(maxWidth: 700).padding(16).frame(maxWidth: .infinity)
            }
            .navigationTitle(group.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .background(PredictionsBackground(tint: .indigo))
            .sheet(item: $editing) { q in
                PPickSheet(title: q.title, items: PPickItem.drivers, current: answers[q.rawValue] ?? [], minCount: q.minPlaces, maxCount: q.maxPlaces) { save(q, $0) }
            }
            .task { await load() }
        }
        .environment(\.colorScheme, .dark)
    }

    private func load() async {
        guard let round else { return }
        do { answers = try await store.client.groupAnswers(group.id, round: round); loaded = true }
        catch { self.error = PredictionsStore.describe(error) }
    }

    private func save(_ q: PQ, _ values: [String]) {
        guard let round else { return }
        answers[q.rawValue] = values
        let all = answers
        Task {
            do { try await store.client.saveGroupAnswers(group.id, round: round, all); error = nil }
            catch { self.error = PredictionsStore.describe(error) }
        }
    }
}
