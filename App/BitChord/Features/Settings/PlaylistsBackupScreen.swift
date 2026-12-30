import BitChordCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Backups, as far as this app can take them without a cloud account of its own.
///
/// Settings and listening history already export through `SettingsBackup`; this screen adds the
/// playlists this device keeps (the ones made here or imported from Spotify), as one JSON file
/// handed to the share sheet — which is how a backup reaches Files, iCloud Drive or anywhere else
/// the sheet lists. Google Drive is named, and honestly marked unconfigured: it needs an OAuth
/// client this app does not ship.
struct PlaylistsBackupScreen: View {
    @Environment(AppModel.self) private var model
    @State private var file: URL?
    @State private var count = 0
    @State private var ready = false
    @State private var importing = false
    @State private var importStatus: String?

    var body: some View {
        List {
            Section {
                LabeledContent("Playlists on this device", value: "\(count)")
                if let file {
                    ShareLink(item: file) {
                        Label("Export playlists file", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("backup.sharePlaylists")
                } else if ready {
                    Text("No playlists to export yet")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Preparing…")
                        .foregroundStyle(.secondary)
                }

                Button {
                    importing = true
                } label: {
                    Label("Import playlists file", systemImage: "square.and.arrow.down")
                }
                .accessibilityIdentifier("backup.importPlaylists")

                if let importStatus {
                    Text(importStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Playlists")
            } footer: {
                Text("One JSON file with every playlist kept on this device. Settings and listening history have their own export and import. Importing adds the playlists the file holds and keeps the ones already here.")
            }

            Section {
                Label("Files — including iCloud Drive", systemImage: "folder")
                Label("AirDrop, Mail, and anything else the share sheet lists", systemImage: "square.and.arrow.up.on.square")
            } header: {
                Text("Where it goes")
            }

            Section {
                Label {
                    Text("Google Drive")
                } icon: {
                    Image(systemName: "externaldrive.badge.icloud")
                }
                .foregroundStyle(.secondary)
                Text("Not configured: this build has no Google OAuth client, so it cannot sign in to Drive. Until it does, save the file to Drive through Files.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Cloud")
            }
        }
        .navigationTitle("Backup")
        .navigationBarTitleDisplayMode(.inline)
        .task { prepare() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
            importPlaylists(result)
        }
        .accessibilityIdentifier("screen.backup")
    }

    /// Whichever of a backup's shapes the file has: the store's own `[DevicePlaylist]` array, or
    /// the older `{ "playlists": [...] }` wrapper. Nil when neither decodes.
    private func playlists(in data: Data) throws -> [DevicePlaylist] {
        let decoder = JSONDecoder()
        if let list = try? decoder.decode([DevicePlaylist].self, from: data) { return list }
        struct Wrapped: Decodable { let playlists: [DevicePlaylist] }
        return try decoder.decode(Wrapped.self, from: data).playlists
    }

    private func importPlaylists(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let incoming = try playlists(in: data)
            let added = CollectionsStore.shared(for: model).devicePlaylists.adopt(incoming)
            importStatus = added == 0
                ? "Nothing new: every playlist in that file is already here."
                : "Added \(added) playlist\(added == 1 ? "" : "s")."
            prepare()
        } catch {
            importStatus = "Could not read that file: \(error.localizedDescription)"
        }
    }

    /// Copies the store's file into a dated one in `tmp`, so the share sheet hands over a backup
    /// rather than the live store the app keeps writing to.
    private func prepare() {
        let source = URL.applicationSupportDirectory
            .appending(path: "BitChord", directoryHint: .isDirectory)
            .appending(path: "DevicePlaylists", directoryHint: .isDirectory)
            .appending(path: "playlists.json")
        guard let data = try? Data(contentsOf: source) else {
            ready = true
            return
        }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let target = URL.temporaryDirectory.appending(path: "BitChord Playlists \(stamp).json")
        do {
            try data.write(to: target)
            count = (try? JSONSerialization.jsonObject(with: data) as? [Any])?.count ?? 0
            if count == 0, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let list = object["playlists"] as? [Any] {
                count = list.count
            }
            file = target
        } catch {
            count = 0
        }
        ready = true
    }
}
