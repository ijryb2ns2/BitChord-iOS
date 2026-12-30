import Automix
import BitChordCore
import SwiftUI

/// The ten mix styles, as a list you can pick from.
///
/// They are grouped the way they actually differ: the off-grid ones work on any pair (they are
/// timed in seconds), and the on-grid ones need the outgoing song's bars — with the beat-matched
/// ones also stretching the incoming track onto its tempo. Saying that in the list is more useful
/// than a flat list of names, because it is why the same style can sound different on two songs.
struct AutomixMixStyleScreen: View {
    @Environment(AppSettings.self) private var settings

    /// What the settings row shows for a stored value, including the `auto` default.
    static func label(for id: String) -> String {
        guard let style = MixStyleID(id: id) else { return "Auto" }
        return MixStyles.style(style).name.capitalized
    }

    private var selection: String { settings.automixMixStyle }

    var body: some View {
        Form {
            Section {
                row(id: "auto", title: "Auto", detail: "Let Automix pick the style each pair can support.")
            } header: {
                Text("Automatic")
            } footer: {
                Text("The planner weighs the pair's beat confidence, tempo distance and vocal clash before choosing. Naming a style below keeps that timing but always renders the blend the same way.")
            }

            Section("Any pair") {
                ForEach(MixStyleID.allCases.filter { !MixStyles.style($0).onGrid }, id: \.self) { id in
                    row(id: id.rawValue, title: MixStyles.style(id).name.capitalized,
                        detail: detail(for: MixStyles.style(id)))
                }
            }

            Section {
                ForEach(MixStyleID.allCases.filter { MixStyles.style($0).onGrid }, id: \.self) { id in
                    row(id: id.rawValue, title: MixStyles.style(id).name.capitalized,
                        detail: detail(for: MixStyles.style(id)))
                }
            } header: {
                Text("On the beat grid")
            } footer: {
                Text("These need the outgoing track's beat grid. A pair whose beats aren't measured falls back to a blend that needs none.")
            }
        }
        .navigationTitle("Mix style")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(id: String, title: String, detail: String) -> some View {
        Button {
            settings.automixMixStyle = id
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if selection == id {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("mixStyle.\(id)")
    }

    private func detail(for style: MixStyle) -> String {
        var parts: [String] = []
        if let bars = style.bars {
            parts.append("\(bars) bars, at least \(style.minBars)")
        } else if let seconds = style.seconds {
            parts.append(String(format: "%.1fs", seconds))
        }
        if style.beatMatched { parts.append("tempo matched") }
        if style.usesFilters { parts.append("filtered") }
        if style.echoes { parts.append("echo on the outgoing") }
        return parts.joined(separator: " · ")
    }
}
