import BitChordCore
import Canvas
import SwiftUI

/// Where the signature service is named, and whether it is trusted enough to ask.
///
/// A page of its own rather than a row with a field in it: a base URL is up to 500 characters, and
/// a settings list that has to lay out a text field beside a title is one that truncates the very
/// thing the listener is typing.
struct ArtistSignatureSetupScreen: View {
    @Environment(AppSettings.self) private var settings

    @State private var checking = false
    @State private var status: String?

    private var trimmed: String { ArtistSignatureClient.normalize(settings.artistSignatureBaseURL) }
    private var valid: Bool { ArtistSignatureClient.isValid(settings.artistSignatureBaseURL) }

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Toggle("Use a signature service", isOn: $settings.artistSignatureEnabled)
                TextField("https://signatures.example.com", text: $settings.artistSignatureBaseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .accessibilityIdentifier("signature.baseURL")
            } header: {
                Text("Server")
            } footer: {
                Text("Signatures are fetched from `{server}/v1/signatures?artist=` by name. Nothing is requested until this is on and a server is named.")
            }

            Section {
                Button {
                    check()
                } label: {
                    HStack {
                        Text(checking ? "Checking…" : "Check server")
                        Spacer()
                        if checking { ProgressView() }
                    }
                }
                .disabled(checking || !valid || trimmed.isEmpty)
                .accessibilityIdentifier("signature.check")

                if let status {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                if !valid, !settings.artistSignatureBaseURL.isEmpty {
                    Text("That is not an http(s) address, so it will not be used.")
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Artist signatures")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func check() {
        checking = true
        status = nil
        Task {
            let client = ArtistSignatureClient()
            let ok = await client.checkHealth(base: settings.artistSignatureBaseURL)
            status = ok ? "Server answered \(trimmed)/v1/health." : "No answer from \(trimmed)/v1/health."
            checking = false
        }
    }
}
