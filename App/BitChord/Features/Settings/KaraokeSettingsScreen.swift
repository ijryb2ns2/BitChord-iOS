import Automix
import SwiftUI

/// Karaoke's own page: what the separation needs, what it costs, and how to get the space back.
///
/// A stem is a whole track's worth of audio per song, so this is a storage decision as much as a
/// feature switch — and one the listener can undo at any time without losing anything that cannot
/// be made again.
struct KaraokeSettingsScreen: View {
    @State private var confirmingClear = false
    @Environment(AppModel.self) private var app
    @State private var bytes: Int64 = KaraokeStore.bytesOnDisk()
    @State private var stems: Int = 0

    private var modelInstalled: Bool { AnalyzerModelStore.hasVocalsModel }

    var body: some View {
        Form {
            if let detail = app.karaoke.failureDetail {
                Section {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("karaoke.failure")
                } header: {
                    Text("Last attempt")
                }
            }

            Section {
                HStack {
                    Text("Vocal model")
                    Spacer()
                    Text(modelInstalled ? "Installed" : "Not downloaded")
                        .foregroundStyle(modelInstalled ? Color.secondary : Color.orange)
                }
                if modelInstalled {
                    Text("open-unmix's vocals graph, 9 MB. It runs entirely on this device.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Add it from Analysis models above; karaoke cannot separate anything without it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Separation")
            } footer: {
                Text("Karaoke removes the singer from the mix in the frequency domain, then plays the result under the lyric line. A four-minute track takes a while to render the first time and is instant after that.")
            }

            Section {
                HStack {
                    Text("Separated tracks")
                    Spacer()
                    Text("\(stems)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack {
                    Text("On disk")
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Button(role: .destructive) {
                    confirmingClear = true
                } label: {
                    Text("Clear separated instrumentals")
                }
                .disabled(bytes == 0)
                .accessibilityIdentifier("karaoke.clear")
            } footer: {
                Text("These files are kept apart from downloads and are never backed up. Clearing them only means the next karaoke pass has to run again.")
            }
        }
        .navigationTitle("Karaoke")
        .navigationBarTitleDisplayMode(.inline)
        .task { refresh() }
        .confirmationDialog("Clear separated instrumentals?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                try? KaraokeStore.clear()
                refresh()
            }
        } message: {
            Text("Every separated track on this device will be deleted.")
        }
    }

    private func refresh() {
        bytes = KaraokeStore.bytesOnDisk()
        stems = KaraokeStore.separatedCount()
    }
}
