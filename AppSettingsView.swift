import SwiftUI

struct AppSettingsView: View {
    @AppStorage(AppPreferenceKey.language) private var language = "system"
    @AppStorage(AppPreferenceKey.distance) private var distanceUnit = AppDistanceUnit.kilometres
    @AppStorage(AppPreferenceKey.temperature) private var temperatureUnit = AppTemperatureUnit.celsius

    private let languages: [(code: String, name: String)] = [
        ("system", "System language"),
        ("fr", "Français"), ("en", "English"), ("es", "Español"),
        ("de", "Deutsch"), ("ru", "Русский"), ("zh-Hans", "简体中文"),
        ("ja", "日本語"), ("pt-BR", "Português (Brasil)"), ("it", "Italiano")
    ]

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return build.map { version + " (" + $0 + ")" } ?? version
    }

    var body: some View {
        NavigationStack {
            Form {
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
                    .pickerStyle(.navigationLink)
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
                    .pickerStyle(.navigationLink)

                    Picker(selection: $temperatureUnit) {
                        ForEach(AppTemperatureUnit.allCases) { unit in
                            Text(verbatim: CircuitL10n.text(unit.title)).tag(unit)
                        }
                    } label: {
                        Label(CircuitL10n.text("Temperature"), systemImage: "thermometer.medium")
                    }
                    .pickerStyle(.navigationLink)
                } header: {
                    Text(verbatim: CircuitL10n.text("Units"))
                } footer: {
                    Text(verbatim: CircuitL10n.text("Your choices are saved automatically."))
                }

                Section {
                    LabeledContent {
                        Text(verbatim: distanceUnit.distanceLabel(5))
                    } label: {
                        Text(verbatim: CircuitL10n.text("Distance"))
                    }
                    LabeledContent {
                        Text(verbatim: distanceUnit.speedText(300) + " " + distanceUnit.speedSymbol)
                    } label: {
                        Text(verbatim: CircuitL10n.text("Speed"))
                    }
                    LabeledContent {
                        Text(verbatim: temperatureUnit.temperatureLabel(25))
                    } label: {
                        Text(verbatim: CircuitL10n.text("Temperature"))
                    }
                } header: {
                    Text(verbatim: CircuitL10n.text("Unit preview"))
                }

                CircuitMapStorageSettings()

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
            .navigationTitle(CircuitL10n.text("Settings"))
        }
        .environment(\.locale, CircuitL10n.locale(language: language))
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
            NavigationLink {
                AppDownloadedDataView()
            } label: {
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
