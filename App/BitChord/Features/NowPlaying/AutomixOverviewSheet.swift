import Foundation
import SwiftUI

/// Automix's view of the track that is playing: the numbers the transition planner reads, and
/// nothing it does not. Ports the Android "Automix overview" affordance.
///
/// The numbers come from the same on-disk store the planner uses
/// (`Application Support/smart_analysis`, one JSON file per track, named by the Java-style hash of
/// the track id). Decoding is repeated here rather than reaching into the Automix module, so the
/// sheet stands on its own and reads exactly what the planner will read.
///
/// No state is invented: a track nobody has analysed says so, and says when the numbers arrive.
struct AutomixOverviewSheet: View {
    let videoId: String
    let title: String

    @Environment(\.dismiss) private var dismiss
    @State private var overview: AutomixOverviewFile?
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                Text("Automix overview")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                Text(title)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 19)

            Divider().overlay(Color.white.opacity(0.12))

            ScrollView {
                content
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
            }

            Divider().overlay(Color.white.opacity(0.12))

            Button {
                dismiss()
            } label: {
                Text("Done")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("automix.done")
        }
        .presentationBackground { Color(white: 0.07) }
        .presentationDragIndicator(.visible)
        .task(id: videoId) {
            overview = AutomixOverviewFile.load(videoId: videoId)
            loaded = true
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.automixOverview")
    }

    @ViewBuilder
    private var content: some View {
        if let overview {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(overview.sections) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(section.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.55))
                            .textCase(.uppercase)
                        ForEach(section.rows) { row in
                            HStack(alignment: .firstTextBaseline) {
                                Text(row.label)
                                    .foregroundStyle(.white.opacity(0.6))
                                Spacer(minLength: 12)
                                Text(row.value)
                                    .foregroundStyle(.white.opacity(0.92))
                                    .multilineTextAlignment(.trailing)
                            }
                            .font(.subheadline)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        } else if loaded {
            VStack(alignment: .leading, spacing: 10) {
                Text("No analysis stored for this track yet")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text("Automix measures a track when it is queued, so the overview fills in a few seconds after the track starts loading. Until then the planner has nothing to read and falls back to a plain crossfade.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: 120)
        }
    }
}

/// The stored payload, read straight from the analyzer's file.
///
/// Only the fields the planner reads are kept in the file, and every one of them is optional here
/// so an entry written by an older build still shows whatever it did measure rather than nothing.
struct AutomixOverviewFile: Decodable {
    static let schemaVersion = 1

    var version: Int?
    var duration: Double?
    var bpm: Double?
    var beatInterval: Double?
    var beatConfidence: Double?
    var firstBeat: Double?
    var downbeats: [Double]?
    var phraseBoundaries: [Double]?
    var key: String?
    var keyConfidence: Double?
    var audibleStartTime: Double?
    var pickupTime: Double?
    var introEndTime: Double?
    var outroStartTime: Double?
    var contentEndTime: Double?
    var mixInTime: Double?
    var mixOutTime: Double?
    var mixInCandidates: [Cue]?
    var mixOutCandidates: [Cue]?
    var energyCurve: [Sample]?
    var lowEnergyCurve: [Sample]?
    var vocalActivityMask: [Double]?
    var vocalProbability: Double?

    struct Cue: Decodable {
        var time: Double?
        var score: Double?
        var type: String?
    }

    struct Sample: Decodable {
        var time: Double?
        var energy: Double?
    }
}

extension AutomixOverviewFile {
    /// `Application Support/smart_analysis`, the same directory `AutomixAnalysisStore` writes.
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("smart_analysis", isDirectory: true)
    }

    /// The same name the store gives it: the track id's Java `String.hashCode` as an unsigned
    /// value, then its UTF-16 length. Swift's own hash is seeded per launch, so it cannot be used.
    static func fileName(for trackId: String) -> String {
        var hash: Int32 = 0
        for unit in trackId.utf16 { hash = hash &* 31 &+ Int32(unit) }
        return "\(UInt32(bitPattern: hash))_\(trackId.utf16.count).json"
    }

    static func load(videoId: String) -> AutomixOverviewFile? {
        guard !videoId.isEmpty else { return nil }
        let file = directory.appendingPathComponent(fileName(for: videoId))
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard let decoded = try? JSONDecoder().decode(AutomixOverviewFile.self, from: data) else { return nil }
        // An entry from an older schema is the store's to discard; it is not shown as current here.
        guard decoded.version ?? Self.schemaVersion == Self.schemaVersion else { return nil }
        return decoded
    }
}

extension AutomixOverviewFile {
    struct Section: Identifiable {
        let id = UUID()
        let title: String
        let rows: [Row]
    }

    struct Row: Identifiable {
        let id = UUID()
        let label: String
        let value: String
    }

    var isMeasured: Bool { (bpm ?? 0) > 0 }

    var sections: [Section] {
        var sections: [Section] = []

        sections.append(Section(title: "Analysis", rows: [
            Row(label: "State", value: isMeasured ? "Measured" : "Measured without a tempo"),
            Row(label: "Track length", value: Self.time(duration ?? 0)),
            Row(label: "Stored entry", value: "schema \(version ?? Self.schemaVersion)")
        ]))

        if isMeasured {
            var tempo: [Row] = [
                Row(label: "BPM", value: String(format: "%.1f", bpm ?? 0)),
                Row(label: "Beat interval", value: String(format: "%.0f ms", (beatInterval ?? 0) * 1000)),
                Row(label: "Beat confidence", value: Self.percent(beatConfidence ?? 0)),
                Row(label: "First beat", value: Self.time(firstBeat ?? 0))
            ]
            if let downs = downbeats, !downs.isEmpty {
                tempo.append(Row(label: "Downbeats", value: "\(downs.count)"))
            }
            if let phrases = phraseBoundaries, !phrases.isEmpty {
                tempo.append(Row(label: "Phrase boundaries", value: "\(phrases.count)"))
            }
            sections.append(Section(title: "Tempo", rows: tempo))
        }

        let keyName = (key ?? "")
        if !keyName.isEmpty {
            sections.append(Section(title: "Key", rows: [
                Row(label: "Detected key", value: keyName),
                Row(label: "Confidence", value: Self.percent(keyConfidence ?? 0))
            ]))
        }

        if let intro = introEndTime, let outro = outroStartTime {
            sections.append(Section(title: "Structure", rows: [
                Row(label: "Audible start", value: (audibleStartTime ?? 0) > 0 ? Self.time(audibleStartTime ?? 0) : "—"),
                Row(label: "Intro ends", value: Self.time(intro)),
                Row(label: "Outro starts", value: Self.time(outro)),
                Row(label: "Content ends", value: Self.time(contentEndTime ?? 0))
            ]))
        }

        var vocals: [Row] = []
        if let probability = vocalProbability {
            vocals.append(Row(label: "Vocal likelihood", value: Self.percent(probability)))
        }
        if let mask = vocalActivityMask, !mask.isEmpty {
            let sung = mask.filter { $0 >= 0.5 }.count
            vocals.append(Row(label: "Vocal activity", value: String(format: "%d%% of %.0f s", Int((Double(sung) / Double(mask.count) * 100).rounded()), duration ?? 0)))
        }
        if !vocals.isEmpty {
            sections.append(Section(title: "Vocals", rows: vocals))
        }

        var mix: [Row] = []
        if let mixIn = mixInTime, mixIn > 0 {
            mix.append(Row(label: "Mix in", value: "\(Self.time(mixIn)) \(Self.cueType(mixInCandidates))"))
        }
        if let mixOut = mixOutTime, mixOut > 0 {
            mix.append(Row(label: "Mix out", value: "\(Self.time(mixOut)) \(Self.cueType(mixOutCandidates))"))
        }
        if let count = mixInCandidates?.count, count > 0 {
            mix.append(Row(label: "Entry candidates", value: "\(count)"))
        }
        if let count = mixOutCandidates?.count, count > 0 {
            mix.append(Row(label: "Exit candidates", value: "\(count)"))
        }
        if !mix.isEmpty {
            sections.append(Section(title: "Transition", rows: mix))
        }

        var energy: [Row] = []
        if let curve = energyCurve, !curve.isEmpty {
            energy.append(Row(label: "Energy samples", value: "\(curve.count)"))
        }
        if let low = lowEnergyCurve, !low.isEmpty {
            energy.append(Row(label: "Low-band samples", value: "\(low.count)"))
        }
        if !energy.isEmpty {
            sections.append(Section(title: "Energy", rows: energy))
        }

        return sections
    }

    private static func cueType(_ candidates: [Cue]?) -> String {
        guard let best = candidates?.max(by: { ($0.score ?? 0) < ($1.score ?? 0) }),
              let type = best.type, !type.isEmpty else { return "" }
        return "(\(type.replacingOccurrences(of: "_", with: " ")))"
    }

    static func percent(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        return String(format: "%.0f%%", value * 100)
    }

    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
