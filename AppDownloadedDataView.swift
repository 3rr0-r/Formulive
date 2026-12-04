import SwiftUI
import Foundation

nonisolated enum AppDownloadKind: String, CaseIterable, Sendable, Identifiable {
    case json, maps2D, maps3D, metadata, network
    var id: String { rawValue }
    var title: String {
        switch self {
        case .json: return "JSON data"
        case .maps2D: return "2D maps"
        case .maps3D: return "3D maps"
        case .metadata: return "Catalogues and versions"
        case .network: return "Network cache"
        }
    }
}

/// Ce que voit l'utilisateur : des catégories, jamais des fichiers.
nonisolated enum AppDownloadCategory: String, CaseIterable, Identifiable, Sendable {
    case circuitMaps, raceData, temporary
    var id: String { rawValue }
    var title: String {
        switch self {
        case .circuitMaps: return "Circuit maps"
        case .raceData: return "Race data"
        case .temporary: return "Temporary data"
        }
    }
    var symbol: String {
        switch self {
        case .circuitMaps: return "map"
        case .raceData: return "flag.checkered"
        case .temporary: return "clock.arrow.circlepath"
        }
    }
}
extension AppDownloadKind {
    nonisolated var category: AppDownloadCategory {
        switch self {
        case .maps2D, .maps3D: return .circuitMaps
        case .json, .metadata: return .raceData
        case .network: return .temporary
        }
    }
}

nonisolated struct AppDownloadItem: Identifiable, Sendable {
    let id: String
    let name: String
    let detail: String
    let kind: AppDownloadKind
    let bytes: Int64
    let files: [URL]
}

actor AppDownloadStorage {
    static let shared = AppDownloadStorage()
    private var deleting = false
    private var roots: [URL] {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let cache = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return [support.appendingPathComponent("AppResources"), CircuitFIAFiles.root,
                support.appendingPathComponent("PrototypeServerMaps"), cache.appendingPathComponent("PrototypeServerMaps")]
    }

    func inventory() async -> [AppDownloadItem] {
        let fm = FileManager.default
        var files: [URL] = []
        for root in roots {
            guard (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
                  let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if values?.isSymbolicLink == true { enumerator.skipDescendants(); continue }
                if values?.isRegularFile == true { files.append(url) }
            }
        }
        var labels: [String: String] = [:]
        // Label hashed scene files by their exact server identity, no aliases.
        for file in files where file.lastPathComponent == "catalogue.json" {
            if let bytes = try? Data(contentsOf: file),
               let catalogue = try? JSONDecoder().decode(PrototypeMapServer.Catalogue.self, from: bytes) {
                for entry in catalogue.circuits {
                    for (name, info) in entry.files ?? [:] {
                        labels[info.sha256 + "-" + name] = "\(entry.year) · \(entry.circuit)"
                    }
                }
            }
        }
        var items: [AppDownloadItem] = []
        for file in files.sorted(by: { $0.path < $1.path }) where !file.lastPathComponent.hasSuffix(".version.json") {
            let name = file.lastPathComponent
            var companions = [file]
            let version = file.appendingPathExtension("version.json")
            if files.contains(version) { companions.append(version) }
            let kind: AppDownloadKind
            if name.hasSuffix(".f1maps") { kind = .maps2D }
            else if name.hasSuffix("-scene.json") || name.hasSuffix("-map.svg") { kind = .maps3D }
            else if name == "catalogue.json" { kind = .metadata }
            else { kind = .json }
            let display: String
            if let circuit = labels[name] {
                display = circuit + (name.hasSuffix("-scene.json") ? " · 3D" : name.hasSuffix("-map.svg") ? " · SVG" : " · source_manifest.json")
            } else if name == "fia_calibration.json" || name == "fia_circuits.json" {
                display = name + " · " + file.deletingLastPathComponent().lastPathComponent
            } else { display = name }
            var detail = file.path.contains("/Library/Caches/") ? "Temporary cache" : "Kept on this device"
            if let data = try? Data(contentsOf: version),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let updated = object["updated_at"] as? String {
                detail = updated
            }
            let bytes = companions.reduce(Int64(0)) { total, url in
                total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            items.append(AppDownloadItem(id: file.path, name: display, detail: detail, kind: kind, bytes: bytes, files: companions))
        }
        // Orphaned version sidecars remain visible and removable too.
        for file in files where file.lastPathComponent.hasSuffix(".version.json") {
            // Generic companion matching also supports .f1maps.version.json.
            let targetPath = String(file.path.dropLast(".version.json".count))
            guard !fm.fileExists(atPath: targetPath) else { continue }
            let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            items.append(AppDownloadItem(id: file.path, name: file.lastPathComponent, detail: "Version", kind: .metadata, bytes: size, files: [file]))
        }
        let network = await CircuitLocalHTTP.shared.downloadedCacheBytes() + URLCache.shared.currentDiskUsage
        if network > 0 {
            items.append(AppDownloadItem(id: "network-cache", name: "Network cache", detail: "Timing and HTTP responses",
                kind: .network, bytes: Int64(network), files: []))
        }
        return items
    }

    /// IDs are resolved again here, not trusted as arbitrary filesystem paths.
    func remove(ids: Set<String>?, kind: AppDownloadKind? = nil) async throws {
        guard !deleting else { throw CocoaError(.fileWriteUnknown) }
        deleting = true
        AppDownloadCommit.shared.beginDeletion()
        defer { AppDownloadCommit.shared.endDeletion(); deleting = false }
        await AppResourceSync.shared.cancelDownloads()
        await CircuitFIASync.shared.cancelDownloads()
        await PrototypeMapServer.shared.invalidateDownloads()
        let items = await inventory().filter { item in
            (ids == nil || ids!.contains(item.id)) && (kind == nil || item.kind == kind)
        }
        var errors: [String] = []
        for item in items {
            if item.kind == .network {
                await CircuitLocalHTTP.shared.clearDownloadedCache()
                URLCache.shared.removeAllCachedResponses()
            }
            for file in item.files {
                // Only regular files in the explicit download roots can be removed.
                let resolved = file.resolvingSymlinksInPath().standardizedFileURL.path
                guard roots.contains(where: { resolved.hasPrefix($0.resolvingSymlinksInPath().standardizedFileURL.path + "/") }),
                      (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { continue }
                do { try FileManager.default.removeItem(at: file) }
                catch { errors.append(file.lastPathComponent + " : " + error.localizedDescription) }
            }
        }
        await CircuitMapLoader.shared.invalidate()
        await MainActor.run {
            CircuitCalibrationLibrary.invalidate()
            NotificationCenter.default.post(name: .appDownloadsRemoved, object: nil)
        }
        if !errors.isEmpty {
            throw NSError(domain: "AppStorage", code: 1, userInfo: [NSLocalizedDescriptionKey: errors.joined(separator: "\n")])
        }
    }
}

struct AppDownloadedDataView: View {
    private struct Removal: Identifiable {
        let id = UUID()
        let ids: Set<String>?
        let kind: AppDownloadKind?
        let title: String
    }
    @Environment(\.appSettingsPanel) private var isPanel
    @State private var items: [AppDownloadItem] = []
    @State private var busy = false
    @State private var loaded = false
    @State private var removal: Removal?
    @State private var errorMessage: String?

    private func text(_ value: String) -> String { CircuitL10n.text(value) }
    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        List {
            SettingsRows {
                Section {
                    LabeledContent(text("Total downloaded"), value: size(items.reduce(0) { $0 + $1.bytes }))
                }
                if loaded && items.isEmpty {
                    Text(text("No downloaded data")).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(AppDownloadCategory.allCases) { category in
                        let group = items.filter { $0.kind.category == category }
                        if !group.isEmpty {
                            HStack {
                                Label(text(category.title), systemImage: category.symbol)
                                Spacer()
                                Text(verbatim: size(group.reduce(0) { $0 + $1.bytes })).foregroundStyle(.secondary).monospacedDigit()
                                Button(role: .destructive) {
                                    removal = Removal(ids: Set(group.map(\.id)), kind: nil, title: category.title)
                                } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(text("Delete") + " " + text(category.title))
                            }
                        }
                    }
                }
                if !items.isEmpty {
                    Section {
                        Button(text("Delete all downloaded data"), role: .destructive) {
                            removal = Removal(ids: nil, kind: nil, title: text("All downloaded data"))
                        }
                    } footer: {
                        Text(text("Deleted files are downloaded again when needed. An internet connection may be required. Settings are kept."))
                    }
                }
            }
        }
        .settingsForm(isPanel)
        .disabled(busy)
        .navigationTitle(text("Downloaded data"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if busy { CircuitLoadingIndicator(diameter: 20, label: "Preparing…", domain: .general) }
            }
        }
        .task { await refresh() }
        .refreshable { await refresh() }
        .alert(text("Delete downloaded data?"), isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { request in
            Button(text("Delete"), role: .destructive) { delete(request) }
            Button(text("Cancel"), role: .cancel) {}
        } message: { request in
            Text(text(request.title) + "\n" + text("Deleted files are downloaded again when needed. An internet connection may be required. Settings are kept."))
        }
        .alert(text("Storage error"), isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private func refresh() async {
        items = await AppDownloadStorage.shared.inventory()
        loaded = true
    }
    private func delete(_ request: Removal) {
        busy = true
        Task {
            defer { busy = false }
            do { try await AppDownloadStorage.shared.remove(ids: request.ids, kind: request.kind) }
            catch { errorMessage = error.localizedDescription }
            await refresh()
        }
    }
}
