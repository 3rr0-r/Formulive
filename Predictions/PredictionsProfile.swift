//
//  PredictionsProfile.swift
//  Formulive
//
//  Connexion (Sign in with Apple ou e-mail, via le serveur Game), profil avec éditeur de casque,
//  classement global (podium, puis les voisins du joueur).
//

import SwiftUI
import AuthenticationServices
import CryptoKit

struct PSignInView: View {
    @Environment(PredictionsStore.self) private var store
    @State private var username = ""
    @State private var email = ""
    @State private var password = ""
    private enum Mode { case apple, signIn, create }
    @State private var mode: Mode = .apple
    @State private var nameError: PNameError?
    /// Valeur brute envoyée au serveur ; Apple reçoit son SHA-256.
    @State private var nonce = ""

    private func appleRequest(_ request: ASAuthorizationAppleIDRequest) {
        nonce = UUID().uuidString + UUID().uuidString
        request.requestedScopes = [.fullName]
        request.nonce = SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func appleDone(_ result: Result<ASAuthorization, Error>) {
        guard case .success(let auth) = result, let credential = auth.credential as? ASAuthorizationAppleIDCredential,
              let token = credential.identityToken.flatMap({ String(data: $0, encoding: .utf8) }),
              let code = credential.authorizationCode.flatMap({ String(data: $0, encoding: .utf8) }) else {
            if case .failure(let e) = result, (e as? ASAuthorizationError)?.code != .canceled { store.message = PredictionsStore.describe(e) }
            return
        }
        let name = credential.fullName.map { PersonNameComponentsFormatter().string(from: $0) }.flatMap { $0.isEmpty ? nil : $0 }
        let chosen = username.trimmingCharacters(in: .whitespaces)
        Task {
            await store.signInWithApple(identityToken: token, authorizationCode: code, nonce: nonce, fullName: name,
                                        username: chosen.isEmpty || PNameFilter.check(chosen) != nil ? nil : chosen)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                PixelInvaderIcon().frame(width: 110, height: 80).foregroundStyle(PPalette.good).padding(.top, 30)
                Text("PREDICTIONS").font(.px(28)).tracking(3)
                Text("Predict qualifying and races, climb the ranking, beat your friends. Free, no stakes, just points.")
                    .font(.px(13, .regular)).multilineTextAlignment(.center).foregroundStyle(PPalette.dim)
                VStack(spacing: 12) {
                    if mode != .signIn {
                        TextField("Choose a username", text: $username).font(.px(15)).autocorrectionDisabled().textInputAutocapitalization(.never).pCard()
                        if let nameError { Text(nameError.message).font(.px(12)).foregroundStyle(.red) }
                    }
                    if mode == .apple {
                        #if DEBUG
                        // Compte Apple de test : le profil de signature gratuit n'a pas la capacité « Sign in with Apple ».
                        // Le bouton garde son apparence et ouvre un compte jetable de la préproduction.
                        Button { fakeApple() } label: {
                            Label("Continue with Apple", systemImage: "apple.logo").font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.black).frame(maxWidth: .infinity).frame(height: 48)
                                .background(.white, in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                        #else
                        SignInWithAppleButton(.continue, onRequest: appleRequest, onCompletion: appleDone)
                            .signInWithAppleButtonStyle(.white).frame(height: 48)
                        #endif
                        Button { mode = .signIn } label: { Text("Use email and password").frame(maxWidth: .infinity) }
                            .buttonStyle(PButtonStyle(filled: false))
                    } else {
                        TextField("Email", text: $email).font(.px(14)).keyboardType(.emailAddress).textContentType(.emailAddress)
                            .autocorrectionDisabled().textInputAutocapitalization(.never).pCard()
                        SecureField("Password", text: $password).font(.px(14)).textContentType(mode == .create ? .newPassword : .password).pCard()
                        Button { submit() } label: { Text(mode == .create ? "Create account" : "Sign in").frame(maxWidth: .infinity) }
                            .buttonStyle(PButtonStyle()).disabled(store.isLoading || email.isEmpty || password.isEmpty)
                        Button { mode = mode == .create ? .signIn : .create; nameError = nil } label: {
                            Text(mode == .create ? "I already have an account" : "Create an account").frame(maxWidth: .infinity)
                        }.buttonStyle(PButtonStyle(filled: false))
                        Button { mode = .apple } label: { Text("Back").frame(maxWidth: .infinity) }.buttonStyle(PButtonStyle(filled: false))
                    }
                    if let m = store.message { Text(verbatim: m).font(.px(12)).foregroundStyle(.red).multilineTextAlignment(.center) }
                    if store.isLoading { ProgressView() }
                }
                .frame(maxWidth: 420)
            }
            .padding(24).frame(maxWidth: .infinity)
        }
    }

    #if DEBUG
    private func fakeApple() {
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        let chosen = username.trimmingCharacters(in: .whitespaces)
        let name = !chosen.isEmpty && PNameFilter.check(chosen) == nil ? chosen : "apple\(id)"
        Task {
            await store.register(email: "apple-fake-\(id)@example.invalid", password: "Pw-\(UUID().uuidString)", username: name)
            store.state.provider = "apple"
        }
    }
    #endif

    private func submit() {
        store.message = nil
        let mail = email.trimmingCharacters(in: .whitespaces)
        if mode == .create {
            let n = username.trimmingCharacters(in: .whitespaces)
            if let e = PNameFilter.check(n) { nameError = e; return }
            Task { await store.register(email: mail, password: password, username: n) }
        } else {
            Task { await store.signInWithEmail(email: mail, password: password) }
        }
    }
}

/// Premier pseudo d'un compte qui n'en a pas encore (Sign in with Apple sans pseudo choisi).
struct PUsernameView: View {
    @Environment(PredictionsStore.self) private var store
    @State private var name = ""
    @State private var error: PNameError?

    var body: some View {
        VStack(spacing: 14) {
            PTitle("Choose a username")
            TextField("Username", text: $name).font(.px(16)).autocorrectionDisabled().textInputAutocapitalization(.never).pCard()
            if let error { Text(error.message).font(.px(12)).foregroundStyle(.red) }
            Text("3 to 16 letters, digits or underscores. You can change it later, once every 14 days.")
                .font(.px(11, .regular)).foregroundStyle(PPalette.dim)
            Button { Task { error = await store.claimUsername(name) } } label: { Text("Continue").frame(maxWidth: .infinity) }
                .buttonStyle(PButtonStyle()).disabled(name.isEmpty)
            Button("Sign out") { store.signOut() }.buttonStyle(PButtonStyle(tint: .red, filled: false))
        }
        .frame(maxWidth: 420).padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Profil

struct PProfileView: View {
    @Environment(PredictionsStore.self) private var store
    @Environment(\.appIsInnerScreen) private var inner
    @Environment(\.appMenuInset) private var menuInset
    @State private var renaming = false

    var body: some View {
        @Bindable var store = store
        Group {
            if inner { wideBody($store) } else { narrowBody($store) }
        }
        .navigationTitle(inner ? "" : "Profile").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $renaming) { PRenameSheet().environment(store) }
    }

    private func narrowBody(_ store: Bindable<PredictionsStore>) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                hero
                stats
                PHelmetEditor(helmet: store.state.helmet)
                friends
                reminders(store)
                PLink(value: PRoute.account) { Text("Notifications and account").frame(maxWidth: .infinity) }.buttonStyle(PButtonStyle(tint: PPalette.dim, filled: false))
            Button("Sign out") { self.store.signOut() }.buttonStyle(PButtonStyle(tint: .red, filled: false))
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
    }

    /// Duo ouvert : à gauche, fixes, le casque, les statistiques, les badges et l'historique ; à droite, ce qui se règle.
    private func wideBody(_ store: Bindable<PredictionsStore>) -> some View {
        GeometryReader { geo in
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 14) {
                    heroWide
                    HStack(spacing: 10) { statTiles }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Pas de défilement de page : chaque panneau s'ajuste, et défile seul si son contenu dépasse.
                VStack(spacing: 14) {
                    PHelmetEditor(helmet: store.state.helmet, scrolls: true)
                    friendsWide
                    remindersAndSignOut(store)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: geo.size.height - 24)
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
    }

    private func remindersAndSignOut(_ store: Bindable<PredictionsStore>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Remind me 2 hours before the lock", isOn: store.state.remindersOn).font(.px(13))
            Text("Only if a pick is still empty.")
                .font(.px(11, .regular)).foregroundStyle(PPalette.dim)
            PLink(value: PRoute.account) { Text("Notifications and account").frame(maxWidth: .infinity) }.buttonStyle(PButtonStyle(tint: PPalette.dim, filled: false))
            Button("Sign out") { self.store.signOut() }.buttonStyle(PButtonStyle(tint: .red, filled: false))
        }.pCard()
    }

    private func reminders(_ store: Bindable<PredictionsStore>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Remind me 2 hours before the lock", isOn: store.state.remindersOn).font(.px(13))
            Text("Only if a pick is still empty.")
                .font(.px(11, .regular)).foregroundStyle(PPalette.dim)
        }.pCard()
    }

    private var heroWide: some View {
        HStack(spacing: 16) {
            PFade(store.state.helmet, duration: 0.5) { PHelmetView(helmet: $0, animated: true) }
                .frame(width: 84, height: 84 * 70 / 72)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(verbatim: store.state.username).font(.px(22))
                    Button { renaming = true } label: { Image(systemName: "pencil").frame(width: 32, height: 32) }
                        .buttonStyle(.plain).accessibilityLabel("Change name")
                }
                PBadge(text: store.state.provider == "apple" ? "APPLE ACCOUNT" : "EMAIL ACCOUNT", tint: PPalette.dim)
            }
            Spacer(minLength: 0)
        }
        .pCard()
    }

    private var hero: some View {
        VStack(spacing: 8) {
            PFade(store.state.helmet, duration: 0.5) { PHelmetView(helmet: $0, animated: true) }
                .frame(width: 150, height: 150 * 70 / 72)
            HStack(spacing: 8) {
                Text(verbatim: store.state.username).font(.px(22))
                Button { renaming = true } label: { Image(systemName: "pencil").frame(width: 32, height: 32) }
                    .buttonStyle(.plain).accessibilityLabel("Change name")
            }
            PBadge(text: store.state.provider == "apple" ? "APPLE ACCOUNT" : "EMAIL ACCOUNT", tint: PPalette.dim)
        }
        .frame(maxWidth: .infinity).pCard()
    }

    private var stats: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) { statTiles }
    }

    @ViewBuilder private var statTiles: some View {
        PStatTile(title: "Rank", value: store.myRank.map { "#\($0)" } ?? "—")
        PStatTile(title: "Races played", value: "\(store.state.stats?.racesPlayed ?? 0)")
        PStatTile(title: "Best Grand Prix", value: store.state.stats?.bestGpScore.map { "\($0) pts" } ?? "—")
        PStatTile(title: "Longest streak", value: "\(PSeasonQ.allCases.map { store.streak($0) }.max() ?? 0) GP")
    }

    private var friends: some View {
        VStack(alignment: .leading, spacing: 10) {
            PTitle("Friends and favourites")
            friendsBody
        }.frame(maxWidth: .infinity, alignment: .leading).pCard()
    }

    /// Écran large : le panneau remplit la place restante et sa liste défile seule.
    private var friendsWide: some View {
        VStack(alignment: .leading, spacing: 10) {
            PTitle("Friends and favourites")
            ScrollView { friendsBody }.scrollIndicators(.hidden)
        }.pCard(stretch: .topLeading).frame(maxHeight: 170)
    }

    private var friendsBody: some View { PFriendsBody() }
}

struct PHelmetEditor: View {
    @Environment(PredictionsStore.self) private var store
    @Binding var helmet: PHelmet
    /// Écran large : le panneau prend la hauteur disponible et ses choix de couleurs défilent seuls.
    var scrolls = false
    private enum Part: CaseIterable { case shell, sticker, visor }
    @State private var part: Part = .shell

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PTitle("Customize your helmet")
            HStack(spacing: 6) {
                ForEach(Part.allCases, id: \.self) { p in
                    Button { part = p } label: { Text(label(p)).frame(maxWidth: .infinity) }
                        .buttonStyle(PButtonStyle(filled: part == p))
                }
            }
            if scrolls {
                ScrollView { options }.scrollIndicators(.hidden)
            } else {
                options
            }
            garage
        }.pCard(stretch: scrolls ? .topLeading : nil)
    }

    @ViewBuilder private var options: some View {
        switch part {
        case .shell: colours($helmet.shell)
        case .sticker: sticker
        case .visor: visors
        }
    }

    private func label(_ p: Part) -> LocalizedStringKey {
        switch p { case .shell: "Shell"; case .sticker: "Sticker"; case .visor: "Visor" }
    }

    private func colours(_ selection: Binding<String>) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: scrolls ? 36 : 44), spacing: 8)], spacing: 8) {
            ForEach(PHelmetPalette.all, id: \.self) { hex in
                Button { withAnimation(.easeInOut(duration: 0.5)) { selection.wrappedValue = hex } } label: {
                    Rectangle().fill(Color(pxHex: hex)).frame(height: scrolls ? 30 : 40)
                        .overlay(Rectangle().stroke(selection.wrappedValue == hex ? PPalette.good : PPalette.edge, lineWidth: 3))
                }.buttonStyle(.plain)
            }
        }
    }

    /// Motif et couleur secondaire (celle du motif).
    private var sticker: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)], spacing: 8) {
                ForEach(PSticker.allCases, id: \.self) { st in
                    var preview = helmet
                    let _ = preview.sticker = st
                    Button { helmet.sticker = st } label: {
                        VStack(spacing: 4) {
                            PHelmetAvatar(helmet: preview, size: 52)
                            Text(st.title).font(.px(10))
                        }
                        .padding(6).frame(maxWidth: .infinity)
                        .background(helmet.sticker == st ? PPalette.good.opacity(0.22) : Color.white.opacity(0.07), in: PixelShape(notch: 3))
                        .overlay(PixelShape(notch: 3).stroke(helmet.sticker == st ? PPalette.good : PPalette.edge, lineWidth: 2))
                    }.buttonStyle(.plain)
                }
            }
            Text("Secondary colour").font(.px(11, .regular)).foregroundStyle(PPalette.dim)
            colours($helmet.accent)
        }
    }

    private var visors: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
            ForEach(PVisor.allCases, id: \.self) { v in
                Button { helmet.visor = v } label: {
                    VStack(spacing: 6) {
                        // aperçu de la vitre seule
                        Rectangle().fill(LinearGradient(colors: (v.ramp ?? ["4D5F6B", "8F9EA0", "D4DAD0"]).map { Color(pxHex: $0) },
                                                        startPoint: .leading, endPoint: .trailing))
                            .frame(height: 22)
                        Text(v.title).font(.px(11))
                    }
                    .padding(8).frame(maxWidth: .infinity)
                    .background(helmet.visor == v ? PPalette.good.opacity(0.22) : Color.white.opacity(0.07), in: PixelShape(notch: 3))
                    .overlay(PixelShape(notch: 3).stroke(helmet.visor == v ? PPalette.good : PPalette.edge, lineWidth: 2))
                }.buttonStyle(.plain)
            }
        }
    }

    /// Casques enregistrés (jusqu'à 6) : toucher pour équiper, croix pour retirer.
    private var garage: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                PTitle("Garage")
                Spacer()
                Button { Task { await store.saveToGarage() } } label: { Label("Save this helmet", systemImage: "plus") .font(.px(11)) }
                    .buttonStyle(.plain).foregroundStyle(PPalette.good)
                    .disabled(store.state.garage.contains(helmet) || store.state.garage.count >= 6)
            }
            if store.state.garage.isEmpty {
                Text("Save helmets here and switch between them.").font(.px(11, .regular)).foregroundStyle(PPalette.dim)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(store.state.garage, id: \.self) { h in
                            ZStack(alignment: .topTrailing) {
                                Button { withAnimation(.easeInOut(duration: 0.5)) { helmet = h } } label: {
                                    PHelmetAvatar(helmet: h, size: 56).padding(4)
                                        .overlay(PixelShape(notch: 3).stroke(h == helmet ? PPalette.good : PPalette.edge, lineWidth: 2))
                                }.buttonStyle(.plain)
                                Button { Task { await store.removeFromGarage(h) } } label: {
                                    Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(PPalette.dim)
                                }.buttonStyle(.plain).offset(x: 6, y: -6).accessibilityLabel("Remove helmet")
                            }
                        }
                    }.padding(.top, 6).padding(.trailing, 6)
                }
            }
        }
    }
}

extension Color {
    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: nil)
        return String(format: "%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}

// MARK: - Classement

enum PRankItem: Identifiable {
    case row(Int, PRankRow), gap(Int)
    var id: String { switch self { case .row(_, let r): r.id; case .gap(let i): "gap\(i)" } }
}

/// Podium, puis « … », puis le joueur et ses voisins (n-1, n, n+1) ; tout si la liste est courte.
func pRankWindow(_ rows: [PRankRow], around: Int = 1) -> [PRankItem] {
    var shown = Set(rows.indices.prefix(3))
    if let me = rows.firstIndex(where: \.isMe) {
        shown.formUnion((me - around...me + around).filter { rows.indices.contains($0) })
    }
    var out: [PRankItem] = [], last = -1
    for i in shown.sorted() {
        if i > last + 1 { out.append(.gap(i)) }
        out.append(.row(i, rows[i]))
        last = i
    }
    return out
}

/// Le plus de voisins possible autour du joueur sans dépasser `budget` lignes (podium et « … » compris).
func pRankWindow(_ rows: [PRankRow], fitting budget: Int) -> [PRankItem] {
    var best = pRankWindow(rows, around: 0)
    for k in 1..<max(2, rows.count) {
        let window = pRankWindow(rows, around: k)
        if window.count > budget { break }
        best = window
    }
    return best
}

struct PRankList: View {
    let rows: [PRankRow]
    var around = 1
    /// Si renseigné : nombre de lignes disponibles, la fenêtre autour du joueur s'élargit pour le remplir.
    var budget: Int?
    /// Les lignes ouvrent la fiche du joueur (impossible dans un lien parent, d'où l'option).
    var links = false
    var body: some View {
        VStack(spacing: 2) {
            ForEach(budget.map { pRankWindow(rows, fitting: $0) } ?? pRankWindow(rows, around: around)) { item in
                switch item {
                case .row(let i, let row): PRankRowLink(index: i, row: row, link: links)
                case .gap: Text("…").font(.px(16)).foregroundStyle(PPalette.dim).frame(maxWidth: .infinity)
                }
            }
        }
    }
}

struct PRankRowLink: View {
    let index: Int
    let row: PRankRow
    var link = true
    var body: some View {
        if link {
            PLink(value: PRoute.player(row.id)) { PRankLine(index: index, row: row).contentShape(Rectangle()) }.buttonStyle(.plain)
        } else {
            PRankLine(index: index, row: row)
        }
    }
}

/// Classement complet : filtre tous / amis / favoris, rangs du serveur, suite par curseur.
struct PRankingView: View {
    @Environment(PredictionsStore.self) private var store
    private enum Filter: String, CaseIterable { case all, friends, favourites }
    @State private var filter: Filter = .all

    private func title(_ f: Filter) -> LocalizedStringKey {
        switch f { case .all: "All"; case .friends: "Friends"; case .favourites: "Favourites" }
    }

    var body: some View {
        let rows = store.rows(filter.rawValue)
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    ForEach(Filter.allCases, id: \.self) { f in
                        Button { filter = f } label: { Text(title(f)).frame(maxWidth: .infinity) }
                            .buttonStyle(PButtonStyle(filled: filter == f)).environment(\.dynamicTypeSize, .small)
                    }
                }
                if rows.isEmpty {
                    Text(filter == .all ? "No player ranked yet." : "Nobody here yet.").font(.px(12, .regular)).foregroundStyle(PPalette.dim).padding(.vertical, 16)
                } else {
                    VStack(spacing: 2) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                            if i > 0, let a = rows[i - 1].rank, let b = row.rank, b > a + 1 {
                                Text("…").font(.px(16)).foregroundStyle(PPalette.dim).frame(maxWidth: .infinity)
                            }
                            PRankRowLink(index: i, row: row)
                        }
                    }.pCard()
                    HStack {
                        Text(verbatim: "\(rows.count) / \(store.state.rankTotal[filter.rawValue] ?? rows.count)").font(.px(10, .regular)).foregroundStyle(PPalette.dim)
                        Spacer()
                        if store.state.rankCursor[filter.rawValue] != nil {
                            Button("Load more") { Task { await store.loadMoreRanking(filter.rawValue) } }.buttonStyle(PButtonStyle(filled: false))
                        }
                    }
                }
                Text("Score = 50% Grand Prix + 50% projected season.").font(.px(10, .regular)).foregroundStyle(PPalette.dim)
                if let message = store.message { Text(verbatim: message).font(.px(12, .regular)).foregroundStyle(.red) }
            }
            .frame(maxWidth: 700).padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity)
        }
        .navigationTitle("Ranking").navigationBarTitleDisplayMode(.inline)
        .task { store.message = nil; await store.loadRanking(filter.rawValue) }
        .onChange(of: filter) { _, f in Task { await store.loadRanking(f.rawValue) } }
    }
}
