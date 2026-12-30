import Automix
import BitChordCore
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
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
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
            // Kept live while the sheet is up: an entry refines from a head-only pass to a full one,
            // and the pair's other deck lands on its own schedule, so the panel re-measures rather
            // than freezing on whatever was on disk when it opened.
            while !Task.isCancelled {
                let fresh = AutomixOverviewFile.load(videoId: videoId)
                overview = fresh
                loaded = true
                let pending = fresh == nil || fresh?.provisional == true
                try? await Task.sleep(for: .seconds(pending ? 4 : 15))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.automixOverview")
    }


    /// The pair's panel, built from both tracks' stored analysis and the engine's own fader law.
    ///
    /// Nil when there is no next track, or when the next one has nothing stored yet: a second deck
    /// drawn from guesses would be worse than no panel at all.
    private var mixPanel: MixTransitionPanel? {
        guard let overview, let next = nextSong, let nextFile = AutomixOverviewFile.load(videoId: next.videoId) else { return nil }
        let fade = settings.crossfadeSeconds > 0 ? Double(settings.crossfadeSeconds) : 6
        let outEnd = (overview.mixOutTime ?? 0) > 0 ? overview.mixOutTime! : (overview.contentEndTime ?? 0)
        let outStart = max(0, outEnd - fade)
        let inStart = (nextFile.mixInTime ?? 0) > 0 ? nextFile.mixInTime! : 0
        let inEnd = inStart + fade

        let style = MixStyleID(id: settings.automixMixStyle).map(MixStyles.style)
        let samples = 24
        let fadeOut: [Double] = (0...samples).map { step in
            let x = Double(step) / Double(samples)
            if let style { return MixStyles.value(style, outgoing: true, lane: .gain, x: x) }
            return cos(x * .pi / 2)
        }
        let fadeIn: [Double] = (0...samples).map { step in
            let x = Double(step) / Double(samples)
            if let style { return MixStyles.value(style, outgoing: false, lane: .gain, x: x) }
            return sin(x * .pi / 2)
        }

        let interval = overview.beatInterval ?? 0
        let marks = (overview.downbeats ?? []).filter { $0 >= outStart && $0 <= outEnd && outEnd > outStart }
            .map { ($0 - outStart) / (outEnd - outStart) }
        let beats = interval > 0 ? fade / interval : 0

        return MixTransitionPanel(
            outgoing: MixTransitionPanel.Deck(
                title: title, artist: player.currentSong?.artist ?? "",
                artwork: player.currentSong?.thumbnailUrl,
                bpm: overview.bpm ?? 0, key: overview.key ?? "", duration: overview.duration ?? 0,
                energy: overview.energyCurve ?? [], low: overview.lowEnergyCurve ?? [],
                vocal: overview.vocalActivityMask ?? [],
                blendStart: outStart, blendEnd: outEnd,
                analysing: overview.provisional == true
            ),
            incoming: MixTransitionPanel.Deck(
                title: next.title, artist: next.artist, artwork: next.thumbnailUrl,
                bpm: nextFile.bpm ?? 0, key: nextFile.key ?? "", duration: nextFile.duration ?? 0,
                energy: nextFile.energyCurve ?? [], low: nextFile.lowEnergyCurve ?? [],
                vocal: nextFile.vocalActivityMask ?? [],
                blendStart: inStart, blendEnd: inEnd,
                analysing: nextFile.provisional == true
            ),
            fadeOut: fadeOut, fadeIn: fadeIn, beatMarks: marks, beats: beats,
            bassSwapAt: style?.bassSwapAt, progress: nil,
            accent: .orange
        )
    }

    private var nextSong: Song? {
        guard player.hasNext else { return nil }
        let index = player.currentIndex + 1
        return player.songs.indices.contains(index) ? player.songs[index] : nil
    }

    @ViewBuilder
    private var content: some View {
        if let overview {
            VStack(alignment: .leading, spacing: 18) {
                if let panel = mixPanel {
                    panel
                        .accessibilityHidden(true)
                }
                AutomixWaveformView(overview: overview)
                    .frame(height: 96)
                    .accessibilityHidden(true)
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
    /// True when the entry came from a head-only pass: tempo and entry anchors only.
    var provisional: Bool?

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

        let state: String
        if provisional == true {
            state = "Head only — tempo and entry measured"
        } else {
            state = isMeasured ? "Measured" : "Measured without a tempo"
        }
        sections.append(Section(title: "Analysis", rows: [
            Row(label: "State", value: state),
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

/// The stored curves, drawn: the energy the planner reads, the low band under it, where a vocal was
/// measured, and the anchors a transition would use.
///
/// These are the analyzer's own samples — not a redrawn envelope. A waveform here that came from
/// anything else would be a prettier lie: the point of this panel is to check what the planner sees.
struct AutomixWaveformView: View {
    let overview: AutomixOverviewFile

    private var duration: Double {
        if let value = overview.duration, value > 0 { return value }
        return overview.energyCurve?.last?.time ?? 0
    }

    var body: some View {
        Canvas { context, size in
            guard duration > 0 else { return }
            let energy = overview.energyCurve ?? []
            let low = overview.lowEnergyCurve ?? []
            let mask = overview.vocalActivityMask ?? []

            // Normalised to the loudest sample so a quiet master still fills the box.
            let peak = max(energy.compactMap { $0.energy }.max() ?? 1, 0.0001)
            let middle = size.height * 0.5
            let band = size.height * 0.38

            func x(_ time: Double) -> CGFloat { CGFloat(min(max(time / duration, 0), 1)) * size.width }

            if !mask.isEmpty, mask.count == energy.count {
                for (index, value) in mask.enumerated() where value >= 0.5 {
                    guard index < energy.count, let time = energy[index].time else { continue }
                    let step = max(size.width / CGFloat(energy.count), 0.5)
                    let rect = CGRect(x: x(time), y: 0, width: step, height: size.height * 0.12)
                    context.fill(Path { $0.addRect(rect) }, with: .color(.white.opacity(0.16)))
                }
            }

            if !low.isEmpty {
                var path = Path()
                for (index, sample) in low.enumerated() {
                    guard let time = sample.time else { continue }
                    let height = CGFloat((sample.energy ?? 0) / peak) * band
                    let point = CGPoint(x: x(time), y: middle + height)
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                context.stroke(path, with: .color(.white.opacity(0.22)), lineWidth: 1)
            }

            if !energy.isEmpty {
                var top = Path()
                var bottom = Path()
                for (index, sample) in energy.enumerated() {
                    guard let time = sample.time else { continue }
                    let height = CGFloat((sample.energy ?? 0) / peak) * band
                    let up = CGPoint(x: x(time), y: middle - height)
                    let down = CGPoint(x: x(time), y: middle + height)
                    if index == 0 {
                        top.move(to: up)
                        bottom.move(to: down)
                    } else {
                        top.addLine(to: up)
                        bottom.addLine(to: down)
                    }
                }
                context.fill(top, with: .color(.white.opacity(0.55)))
                context.fill(bottom, with: .color(.white.opacity(0.35)))
            }

            // The anchors, each a hairline with a label-free tick — the numbers are in the rows.
            let marks: [(Double?, Color)] = [
                (overview.introEndTime, .white.opacity(0.28)),
                (overview.outroStartTime, .white.opacity(0.28)),
                (overview.mixInTime, .orange.opacity(0.85)),
                (overview.mixOutTime, .orange.opacity(0.85))
            ]
            for (time, colour) in marks {
                guard let time, time > 0, time <= duration else { continue }
                let lineX = x(time)
                context.stroke(
                    Path { $0.addRect(CGRect(x: lineX, y: 0, width: 1, height: size.height)) },
                    with: .color(colour), lineWidth: 1
                )
            }
        }
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}
