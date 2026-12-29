import Automix
import SwiftUI

/// The two analysis models, and whether this device has them.
///
/// A row rather than a switch: there is nothing to turn on, only something to fetch. Each model
/// says what it is for and what it costs, because "Download 9 MB" with no reason behind it is
/// the kind of button people press once and then avoid.
struct AnalysisModelsRow: View {
    @State private var installed: Set<AnalyzerModelStore.Model> = Set(AnalyzerModelStore.installedModels())
    @State private var busy: AnalyzerModelStore.Model?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(AnalyzerModelStore.Model.allCases, id: \.self) { model in
                row(for: model)
            }
            if let failure {
                Text(failure)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 6)
    }

    private func row(for model: AnalyzerModelStore.Model) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.purpose)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Text(stateLabel(for: model))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            action(for: model)
        }
    }

    @ViewBuilder
    private func action(for model: AnalyzerModelStore.Model) -> some View {
        if busy == model {
            ProgressView()
        } else if installed.contains(model) {
            Button("Remove") {
                try? AnalyzerModelStore.remove(model)
                refresh()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        } else {
            Button(model.sizeLabel) { start(model) }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }

    private func stateLabel(for model: AnalyzerModelStore.Model) -> String {
        if busy == model { return "Downloading…" }
        return installed.contains(model) ? "Installed — \(model.sizeLabel)" : "Not downloaded — \(model.sizeLabel)"
    }

    private func start(_ model: AnalyzerModelStore.Model) {
        failure = nil
        busy = model
        Task {
            do {
                try await AnalyzerModelStore.download(model)
                refresh()
            } catch {
                failure = error.localizedDescription
            }
            busy = nil
        }
    }

    private func refresh() {
        installed = Set(AnalyzerModelStore.installedModels())
    }
}
