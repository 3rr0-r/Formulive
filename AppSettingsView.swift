import SwiftUI

/// Vrai dans le panneau de verre : les pages poussées héritent du même style translucide.
private struct AppSettingsPanelKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var appSettingsPanel: Bool {
        get { self[AppSettingsPanelKey.self] }
        set { self[AppSettingsPanelKey.self] = newValue }
    }
}

/// Pages de Réglages ouvertes dans le panneau : une NavigationStack imbriquée pousserait sur celle de la page
/// principale (plein écran), donc le panneau gère lui-même sa pile.
enum AppSettingsPage: Hashable {
    case languageUnits, storage, timeZone, downloadedData, debug
    var title: String {
        switch self {
        case .languageUnits: return CircuitL10n.text("Language and units")
        case .storage: return CircuitL10n.text("Storage")
        case .timeZone: return CircuitL10n.text("Time zone")
        case .downloadedData: return CircuitL10n.text("Downloaded data")
        case .debug: return "Debug"
        }
    }
}

private struct AppSettingsPushKey: EnvironmentKey { static let defaultValue: ((AppSettingsPage) -> Void)? = nil }
extension EnvironmentValues {
    /// Non nul dans le panneau de verre : ouvre une page dans le panneau.
    var appSettingsPush: ((AppSettingsPage) -> Void)? {
        get { self[AppSettingsPushKey.self] }
        set { self[AppSettingsPushKey.self] = newValue }
    }
}

extension View {
    /// Liste complète (pile de navigation) ou menu déroulant (panneau de verre).
    func settingsPickerStyle() -> some View { modifier(SettingsPickerStyle()) }
}
private struct SettingsPickerStyle: ViewModifier {
    @Environment(\.appSettingsPush) private var push
    @ViewBuilder func body(content: Content) -> some View {
        if push != nil { content.pickerStyle(.menu) } else { content.settingsPickerStyle() }
    }
}

/// Ligne qui ouvre une page : lien de navigation, ou poussée dans le panneau.
struct SettingsPageLink<Label: View>: View {
    @Environment(\.appSettingsPush) private var push
    let page: AppSettingsPage
    @ViewBuilder let label: Label
    var body: some View {
        if let push {
            Button { push(page) } label: {
                HStack { label; Spacer(minLength: 8); Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink { SettingsPageContent(page: page) } label: { label }
        }
    }
}

/// Contenu d'une page de Réglages.
struct SettingsPageContent: View {
    let page: AppSettingsPage
    var body: some View {
        switch page {
        case .languageUnits: AppLanguageUnitsSettingsView()
        case .storage: AppStorageSettingsView()
        case .timeZone: AppTimeZonePickerView()
        case .downloadedData: AppDownloadedDataView()
        case .debug: AppDebugSettingsView()
        }
    }
}

/// Lignes d'un formulaire de réglages : fond translucide dans le panneau de verre.
struct SettingsRows<Content: View>: View {
    @Environment(\.appSettingsPanel) private var isPanel
    @ViewBuilder let content: Content
    var body: some View {
        // Fond du panneau : verre dépoli ; boutons et sélections : verre translucide (clair) par-dessus.
        Group { content }.listRowBackground(isPanel ? AnyView(Color.clear.glassEffect(.clear, in: Rectangle())) : nil)
    }
}

extension View {
    /// Style commun des formulaires de réglages : fond transparent et marges latérales dans le panneau, sans barre de défilement.
    func settingsForm(_ isPanel: Bool) -> some View {
        scrollContentBackground(isPanel ? .hidden : .automatic)
            .scrollIndicators(.hidden)
            .safeAreaPadding(.horizontal, isPanel ? 16 : 0)
            .toolbarBackground(isPanel ? .hidden : .automatic, for: .navigationBar)
    }
}

struct AppSettingsView: View {
    /// Dans le panneau de verre : aucun fond opaque, le verre est fourni par le conteneur.
    var isPanel = false
    @AppStorage(AppPreferenceKey.language) private var language = "system"
    @AppStorage(AppPreferenceKey.lowAnimation) private var lowAnimation = false
    @AppStorage(AppPreferenceKey.analysisBlur) private var analysisBlur = false
    @State private var stack: [AppSettingsPage] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return build.map { version + " (" + $0 + ")" } ?? version
    }

    private var rootForm: some View {
        Form {
            SettingsRows {
                Section {
                    SettingsPageLink(page: .languageUnits) {
                        Label(CircuitL10n.text("Language and units"), systemImage: "globe")
                    }
                    SettingsPageLink(page: .storage) {
                        Label(CircuitL10n.text("Storage"), systemImage: "internaldrive")
                    }
                }

                Section {
                    Toggle(isOn: $lowAnimation) {
                        Label(CircuitL10n.text("Low animation"), systemImage: "wind")
                    }
                } footer: {
                    Text(verbatim: CircuitL10n.text("Turns off animations across the app."))
                }

                Section {
                    Toggle(isOn: $analysisBlur) {
                        Label(CircuitL10n.text("Blur analysis background"), systemImage: "aqi.medium")
                    }
                } footer: {
                    Text(verbatim: CircuitL10n.text("Blurs the contour-line background behind Grand Prix analysis pages."))
                }

                if APP_DEBUG {
                    Section {
                        SettingsPageLink(page: .debug) { Label("Debug", systemImage: "ladybug") }
                    }
                }

                Section {
                    LabeledContent {
                        Text(verbatim: appVersion)
                    } label: {
                        Label(CircuitL10n.text("Version"), systemImage: "info.circle")
                    }
                } header: {
                    Text(verbatim: CircuitL10n.text("About"))
                }
            }
        }
        .settingsForm(isPanel)
    }

    private func push(_ page: AppSettingsPage) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { stack.append(page) }
    }
    private func pop() {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { _ = stack.popLast() }
    }

    /// Panneau : titre et retour dessinés ici, pages remplacées avec un glissement.
    private func panelPage(title: String, back: String?, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if let back {
                    Button(action: pop) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left").font(.body.weight(.semibold))
                            Text(verbatim: back)
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                }
                Spacer(minLength: 0)
            }
            .frame(height: back == nil ? 0 : 30)
            .padding(.horizontal, 32)
            Text(verbatim: title).font(.largeTitle.bold()).padding(.top, 8).padding(.bottom, 4).padding(.horizontal, 32)
            content()
        }
        .padding(.top, 12)
    }

    var body: some View {
        Group {
            if isPanel {
                ZStack {
                    if let page = stack.last {
                        panelPage(title: page.title, back: stack.count > 1 ? stack[stack.count - 2].title : CircuitL10n.text("Settings")) {
                            SettingsPageContent(page: page)
                        }
                        .id(page)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else {
                        panelPage(title: CircuitL10n.text("Settings"), back: nil) { rootForm }
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                }
                .environment(\.appSettingsPush, push)
            } else {
                NavigationStack {
                    rootForm.navigationTitle(CircuitL10n.text("Settings"))
                }
            }
        }
        .environment(\.appSettingsPanel, isPanel)
        .environment(\.locale, CircuitL10n.locale(language: language))
    }
}

/// Langue, unités et fuseau horaire.
private struct AppLanguageUnitsSettingsView: View {
    @Environment(\.appSettingsPanel) private var isPanel
    @Environment(\.appSettingsPush) private var push
    @AppStorage(AppPreferenceKey.language) private var language = "system"
    @AppStorage(AppPreferenceKey.distance) private var distanceUnit = AppDistanceUnit.kilometres
    @AppStorage(AppPreferenceKey.temperature) private var temperatureUnit = AppTemperatureUnit.celsius
    @AppStorage(AppPreferenceKey.timeZone) private var timeZoneID = AppTimeZone.automatic

    private let languages: [(code: String, name: String)] = [
        ("system", "System language"),
        ("fr", "Français"), ("en", "English"), ("es", "Español"),
        ("de", "Deutsch"), ("ru", "Русский"), ("zh-Hans", "简体中文"),
        ("ja", "日本語"), ("pt-BR", "Português (Brasil)"), ("it", "Italiano")
    ]
    private var zones: [String] { TimeZone.knownTimeZoneIdentifiers.sorted() }

    var body: some View {
        Form {
            SettingsRows {
                Section {
                    Picker(selection: $language) {
                        ForEach(languages, id: \.code) { option in
                            Text(verbatim: option.code == "system"
                                 ? CircuitL10n.text("System language") : option.name)
                                .tag(option.code)
                        }
                    } label: {
                        Label(CircuitL10n.text("Language"), systemImage: "globe")
                    }
                    .settingsPickerStyle()
                } header: {
                    Text(verbatim: CircuitL10n.text("Language"))
                } footer: {
                    Text(verbatim: CircuitL10n.text("Language changes apply immediately."))
                }

                Section {
                    Picker(selection: $distanceUnit) {
                        ForEach(AppDistanceUnit.allCases) { unit in
                            Text(verbatim: CircuitL10n.text(unit.title)).tag(unit)
                        }
                    } label: {
                        Label(CircuitL10n.text("Distance and speed"), systemImage: "speedometer")
                    }
                    .settingsPickerStyle()

                    Picker(selection: $temperatureUnit) {
                        ForEach(AppTemperatureUnit.allCases) { unit in
                            Text(verbatim: CircuitL10n.text(unit.title)).tag(unit)
                        }
                    } label: {
                        Label(CircuitL10n.text("Temperature"), systemImage: "thermometer.medium")
                    }
                    .settingsPickerStyle()
                } header: {
                    Text(verbatim: CircuitL10n.text("Units"))
                } footer: {
                    Text(verbatim: CircuitL10n.text("Your choices are saved automatically."))
                }

                Section {
                    if push != nil {
                        SettingsPageLink(page: .timeZone) {
                            LabeledContent {
                                Text(verbatim: timeZoneID == AppTimeZone.automatic ? CircuitL10n.text("Automatic")
                                     : timeZoneID.replacingOccurrences(of: "_", with: " "))
                            } label: {
                                Label(CircuitL10n.text("Time zone"), systemImage: "clock")
                            }
                        }
                    } else {
                        Picker(selection: $timeZoneID) {
                            Text(verbatim: CircuitL10n.text("Automatic")).tag(AppTimeZone.automatic)
                            ForEach(zones, id: \.self) { id in
                                Text(verbatim: id.replacingOccurrences(of: "_", with: " ")).tag(id)
                            }
                        } label: {
                            Label(CircuitL10n.text("Time zone"), systemImage: "clock")
                        }
                        .pickerStyle(.navigationLink)
                    }
                } header: {
                    Text(verbatim: CircuitL10n.text("Time zone"))
                } footer: {
                    Text(verbatim: CircuitL10n.text("Times shown in the app follow this choice. Automatic uses the device time zone."))
                }
            }
        }
        .navigationTitle(CircuitL10n.text("Language and units"))
        .settingsForm(isPanel)
    }
}

/// Liste des fuseaux : ville, régions concernées (tronquées) et décalage en heures ; filtre texte, coche sur le choix courant.
private struct AppTimeZonePickerView: View {
    @Environment(\.appSettingsPanel) private var isPanel
    @Environment(\.locale) private var locale
    @AppStorage(AppPreferenceKey.timeZone) private var timeZoneID = AppTimeZone.automatic
    @State private var filter = ""

    private struct Zone: Identifiable {
        let id: String, city: String, regions: String, offset: String
    }
    private func regions(_ id: String) -> String {
        guard let entry = AppTimeZoneRegions.table[id] else { return "" }
        let country = entry.country.isEmpty ? "" : (locale.localizedString(forRegionCode: entry.country) ?? entry.country)
        return [country, entry.detail].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private static func offset(_ zone: TimeZone) -> String {
        let seconds = zone.secondsFromGMT()
        guard seconds != 0 else { return "0" }
        let h = abs(seconds) / 3600, m = abs(seconds) % 3600 / 60
        return (seconds < 0 ? "−" : "+") + (m == 0 ? "\(h)" : "\(h):" + String(format: "%02d", m))
    }
    private var zones: [Zone] {
        let text = filter.trimmingCharacters(in: .whitespaces).folding(options: .diacriticInsensitive, locale: nil).lowercased()
        return AppTimeZoneRegions.table.keys.sorted().compactMap { id in
            guard let tz = TimeZone(identifier: id) else { return nil }
            let zone = Zone(id: id, city: (id.split(separator: "/").last.map(String.init) ?? id).replacingOccurrences(of: "_", with: " "),
                            regions: regions(id), offset: Self.offset(tz))
            guard !text.isEmpty else { return zone }
            let hay = (id + " " + zone.regions).replacingOccurrences(of: "_", with: " ").folding(options: .diacriticInsensitive, locale: nil).lowercased()
            return hay.contains(text) ? zone : nil
        }
    }
    private func row(_ id: String, city: String, regions: String = "", offset: String = "") -> some View {
        Button { timeZoneID = id } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(Color.accentColor)
                    .opacity(timeZoneID == id ? 1 : 0).frame(width: 16)
                Text(verbatim: city).lineLimit(1).layoutPriority(1)
                Spacer(minLength: 8)
                Text(verbatim: regions).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                Text(verbatim: offset).font(.footnote.monospacedDigit()).frame(minWidth: 40, alignment: .trailing)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    var body: some View {
        Form {
            SettingsRows {
                Section { TextField(CircuitL10n.text("Time zone"), text: $filter).textInputAutocapitalization(.never).autocorrectionDisabled() }
                Section {
                    if filter.isEmpty { row(AppTimeZone.automatic, city: CircuitL10n.text("Automatic")) }
                    ForEach(zones) { zone in row(zone.id, city: zone.city, regions: zone.regions, offset: zone.offset) }
                }
            }
        }
        .navigationTitle(CircuitL10n.text("Time zone"))
        .settingsForm(isPanel)
    }
}

/// Debug (builds de développement) : mêmes réglages qu'avant, dans leur propre sous-page.
private struct AppDebugSettingsView: View {
    @Environment(\.appSettingsPanel) private var isPanel
    var body: some View {
        Form { SettingsRows { DebugSettingsSection() } }
            .navigationTitle("Debug")
            .settingsForm(isPanel)
    }
}

/// Stockage : cartes 3D conservées et données téléchargées.
private struct AppStorageSettingsView: View {
    @Environment(\.appSettingsPanel) private var isPanel
    var body: some View {
        Form {
            SettingsRows { CircuitMapStorageSettings() }
        }
        .navigationTitle(CircuitL10n.text("Storage"))
        .settingsForm(isPanel)
    }
}


// Shared by the ordinary settings page and the prototype configuration page.
struct CircuitMapStorageSettings: View {
    @AppStorage("keepCircuit3DDownloads") private var keepDownloads = true
    @State private var message: String?
    @State private var busy = false
    var body: some View {
        Section {
            Toggle("Conserver les cartes 3D téléchargées",isOn: $keepDownloads)
                .disabled(busy)
                .onChange(of: keepDownloads) { _, value in
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            try await PrototypeMapServer.shared.changePersistence(to: value)
                            message = value ? "Cartes conservées sans limite de durée." : "Cartes placées en cache temporaire ; iOS peut les supprimer."
                        } catch { message = error.localizedDescription }
                    }
                }
            SettingsPageLink(page: .downloadedData) {
                Label(CircuitL10n.text("Downloaded data"), systemImage: "internaldrive")
            }
            if let message { Text(message).font(.footnote) }
        } header: {
            Text("Stockage des cartes")
        } footer: {
            Text("Activé par défaut : les cartes restent sur cet appareil après fermeture de la 3D ou redémarrage de l’app. Le serveur est contacté pour les mises à jour, sans retélécharger une carte inchangée.")
        }
    }
}


/// Réglages en panneau de verre au-dessus de la page précédente (barre latérale, iPhone Duo) :
/// moitié droite de l'écran ouvert (bords haut, bas et droit collés, coins arrondis à gauche),
/// d'un coin à l'autre sur le petit écran. Le contenu reste dans la zone sûre.
struct AppSettingsPanel: View {
    let isWide: Bool
    /// Espace réservé en bas (barre de menu horizontale).
    var bottomInset: CGFloat = 0
    @State private var inset = EdgeInsets()
    private let radius: CGFloat = 44

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: isWide ? radius : 0, bottomLeadingRadius: isWide ? radius : 0,
                               bottomTrailingRadius: 0, topTrailingRadius: 0, style: .continuous)
    }

    var body: some View {
        Color.clear
            // Lue ici, dans la zone sûre : le panneau lui-même s'étend sous les barres.
            .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { inset = $0 }
            .overlay {
                GeometryReader { screen in
                    AppSettingsView(isPanel: true)
                        .safeAreaPadding(inset)
                        .safeAreaPadding(.bottom, bottomInset)
                        .frame(width: isWide ? screen.size.width / 2 : screen.size.width, height: screen.size.height)
                        .clipShape(shape)
                        .background { Color.clear.glassEffect(.regular.tint(.black.opacity(0.3)), in: shape) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                }
                .ignoresSafeArea()
            }
    }
}
