import BitChordCore
import SwiftUI

/// The pair across a blend, as both tracks' stored curves and the transition's own frame.
///
/// A port of the Android mix view's shapes — two decks, the overlap boxed between them, the fader
/// the engine actually rides drawn along the frame, the blend's length under it — over the analysis
/// this app stores: an energy curve, a low band and a vocal mask per track, not the three-band
/// waveform the desktop computes. What is drawn here is what exists; where a band is absent the
/// waveform is drawn without it rather than invented.
struct MixTransitionPanel: View {
    /// One track's side of the panel.
    struct Deck {
        var title: String
        var artist: String
        var artwork: String?
        var bpm: Double
        var key: String
        var duration: Double
        var energy: [AutomixOverviewFile.Sample]
        var low: [AutomixOverviewFile.Sample]
        var vocal: [Double]
        /// Where this track's side of the blend starts and ends, in seconds.
        var blendStart: Double
        var blendEnd: Double
        var analysing: Bool
    }

    var outgoing: Deck
    var incoming: Deck
    /// The engine's fader for the outgoing track at progress 0…1.
    var fadeOut: [Double]
    var fadeIn: [Double]
    /// Beat marks across the blend, 0…1, from the outgoing grid.
    var beatMarks: [Double]
    /// The blend's length in beats; 0 when it is not on a grid.
    var beats: Double
    /// Where the bass changes hands, 0…1, or nil.
    var bassSwapAt: Double?
    /// The playhead, 0…1, while a blend is in flight.
    var progress: Double?
    var accent: Color

    private let contextFraction = 0.24
    private let deckHeight: CGFloat = 110
    private let deckTop: CGFloat = 16
    private let bottomInset: CGFloat = 34
    private let totalHeight: CGFloat = 288

    var body: some View {
        VStack(spacing: 12) {
            header(outgoing)
            decks
            header(incoming)
        }
    }

    private func header(_ deck: Deck) -> some View {
        HStack(alignment: .center, spacing: 12) {
            AsyncImage(url: deck.artwork.flatMap(URL.init(string:))) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.white.opacity(0.08)
            }
            .frame(width: 46, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 3) {
                Text(deck.title.isEmpty ? "—" : deck.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(deck.artist)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 5) {
                if deck.analysing {
                    Text("Measuring…")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.55))
                } else if deck.bpm > 0 {
                    Text(String(format: "%.0f BPM", deck.bpm.rounded()))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                }
                HStack(spacing: 8) {
                    if let camelot = Camelot.of(key: deck.key) {
                        Text(camelot.code)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color(white: 0.08))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(camelot.color, in: RoundedRectangle(cornerRadius: 4))
                    }
                    Text(Self.duration(deck.duration))
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
    }

    private var decks: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let boxLeft = width * boxStart
            let boxRight = width * boxEnd

            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(white: 0.12).opacity(0.85))
                    .frame(width: boxRight - boxLeft, height: totalHeight - 20)
                    .position(x: (boxLeft + boxRight) / 2, y: (totalHeight - 20) / 2)

                Canvas { context, size in
                    let topDeck = deckTop
                    let bottomDeck = size.height - bottomInset - deckHeight
                    draw(context, deck: outgoing, outgoing: true, top: topDeck, size: size,
                         boxLeft: boxLeft, boxRight: boxRight)
                    draw(context, deck: incoming, outgoing: false, top: bottomDeck, size: size,
                         boxLeft: boxLeft, boxRight: boxRight)

                    if let progress {
                        let x = size.width * (boxStart + (boxEnd - boxStart) * min(max(progress, 0), 1))
                        var line = Path()
                        line.move(to: CGPoint(x: x, y: topDeck - 6))
                        line.addLine(to: CGPoint(x: x, y: bottomDeck + deckHeight + 6))
                        context.stroke(line, with: .color(.white.opacity(0.9)), lineWidth: 1.5)
                    }
                }

                Text(chip)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 14))
                    .padding(.bottom, 4)
            }
        }
        .frame(height: totalHeight)
    }

    private var boxStart: CGFloat { contextFraction / (1 + 2 * contextFraction) }
    private var boxEnd: CGFloat { 1 - boxStart }

    private var chip: String {
        guard beats > 0 else {
            return String(format: "%.0fs", max(0, outgoing.blendEnd - outgoing.blendStart))
        }
        let bars = max(1, Int((beats / 4).rounded()))
        return bars == 1 ? "1 bar" : "\(bars) bars"
    }

    /// One deck: its waveform, the frame over the blend, the beat grid inside and the fader along it.
    private func draw(_ context: GraphicsContext, deck: Deck, outgoing: Bool, top: CGFloat,
                      size: CGSize, boxLeft: CGFloat, boxRight: CGFloat) {
        let centre = top + deckHeight / 2
        let floor = top + deckHeight
        let half = deckHeight / 2 * 0.86
        let fader = outgoing ? fadeOut : fadeIn

        let blendLength = max(deck.blendEnd - deck.blendStart, 0.001)
        let contextSeconds = blendLength * contextFraction
        let shownStart = deck.blendStart - contextSeconds
        let secondsPerPoint = (blendLength + 2 * contextSeconds) / max(size.width, 1)

        // The beat grid, under everything.
        if outgoing {
            for (index, mark) in beatMarks.enumerated() {
                let x = boxLeft + (boxRight - boxLeft) * mark
                var grid = Path()
                grid.move(to: CGPoint(x: x, y: top))
                grid.addLine(to: CGPoint(x: x, y: floor))
                context.stroke(grid, with: .color(.white.opacity(index % 4 == 0 ? 0.14 : 0.06)), lineWidth: 1)
            }
        }

        let peak = max(deck.energy.compactMap(\.energy).max() ?? 1, 0.0001)
        if !deck.energy.isEmpty {
            let column = max(CGFloat(blendLength + 2 * contextSeconds) / CGFloat(deck.energy.count) / secondsPerPoint, 0.6)
            for (index, sample) in deck.energy.enumerated() {
                guard let time = sample.time else { continue }
                let x = CGFloat((time - shownStart) / secondsPerPoint)
                guard x >= -column, x <= size.width else { continue }
                let mid = x + column / 2
                let inBlend = mid >= boxLeft && mid <= boxRight
                let silent = outgoing ? mid > boxRight : mid < boxLeft
                let blend = min(max((mid - boxLeft) / max(boxRight - boxLeft, 1), 0), 1)
                let alpha: Double = silent ? 0.32 : (inBlend ? 0.55 + 0.45 * Self.sample(fader, blend) : 1)

                let low = deck.low.indices.contains(index) ? (deck.low[index].energy ?? 0) / peak : 0
                let energy = (sample.energy ?? 0) / peak
                // The low band, then the whole spectrum under it: the two layers this app stores.
                Self.bar(context, x: x, width: column, centre: centre, extent: CGFloat(low) * half, color: accent.opacity(alpha))
                Self.bar(context, x: x, width: column, centre: centre, extent: CGFloat(energy) * half,
                         color: Color.white.opacity(0.32 * alpha))
            }
        } else if deck.analysing {
            var line = Path()
            line.move(to: CGPoint(x: 0, y: centre))
            line.addLine(to: CGPoint(x: size.width, y: centre))
            context.stroke(line, with: .color(.white.opacity(0.15)), lineWidth: 1)
        }

        // The frame: the top edge, and the side where this track starts or ends.
        var frame = Path()
        if outgoing {
            frame.move(to: CGPoint(x: boxLeft, y: top))
            frame.addLine(to: CGPoint(x: boxRight, y: top))
            frame.addLine(to: CGPoint(x: boxRight, y: floor))
        } else {
            frame.move(to: CGPoint(x: boxLeft, y: floor))
            frame.addLine(to: CGPoint(x: boxLeft, y: top))
            frame.addLine(to: CGPoint(x: boxRight, y: top))
        }
        context.stroke(frame, with: .color(Color(red: 0.23, green: 0.61, blue: 0.86)), lineWidth: 2.5)

        // The fader, along the frame: full level at the centre line, silence at the floor.
        if fader.count > 1 {
            var line = Path()
            for (index, level) in fader.enumerated() {
                let x = boxLeft + (boxRight - boxLeft) * CGFloat(index) / CGFloat(max(fader.count - 1, 1))
                let y = floor - (floor - centre) * CGFloat(level)
                if index == 0 { line.move(to: CGPoint(x: x, y: y)) } else { line.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(line, with: .color(Color(red: 0.95, green: 0.76, blue: 0.19)), lineWidth: 2.5)
        }
    }

    private static func bar(_ context: GraphicsContext, x: CGFloat, width: CGFloat, centre: CGFloat,
                            extent: CGFloat, color: Color) {
        guard extent > 0.3 else { return }
        let rect = CGRect(x: x, y: centre - extent, width: width, height: extent * 2)
        context.fill(Path { $0.addRect(rect) }, with: .color(color))
    }

    /// A curve read at `at`, linearly between its samples.
    private static func sample(_ curve: [Double], _ at: Double) -> Double {
        guard !curve.isEmpty else { return 1 }
        let position = min(max(at, 0), 1) * Double(curve.count - 1)
        let index = Int(position)
        let next = min(index + 1, curve.count - 1)
        return curve[index] + (curve[next] - curve[index]) * (position - Double(index))
    }

    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "" }
        let total = Int(seconds.rounded())
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

/// Camelot wheel codes for the keys the analyzer spells ("F minor", "C♯ major").
enum Camelot {
    struct Code {
        var code: String
        var color: Color
    }

    private static let pitchClasses: [String: Int] = [
        "C": 0, "C♯": 1, "D♭": 1, "D": 2, "D♯": 3, "E♭": 3, "E": 4, "F": 5,
        "F♯": 6, "G♭": 6, "G": 7, "G♯": 8, "A♭": 8, "A": 9, "A♯": 10, "B♭": 10, "B": 11
    ]
    private static let major = [8, 3, 10, 5, 12, 7, 2, 9, 4, 11, 6, 1]
    private static let minor = [5, 12, 7, 2, 9, 4, 11, 6, 1, 8, 3, 10]
    private static let hues: [Double] = [165, 135, 100, 55, 30, 10, 345, 310, 280, 245, 215, 190]

    static func of(key: String) -> Code? {
        let parts = key.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "#", with: "♯")
            .replacingOccurrences(of: "b", with: "♭")
            .split(separator: " ")
            .map(String.init)
        guard parts.count == 2, let pitch = pitchClasses[parts[0].prefix(1).uppercased() + String(parts[0].dropFirst())] else {
            return nil
        }
        let isMinor: Bool
        switch parts[1].lowercased() {
        case "minor": isMinor = true
        case "major": isMinor = false
        default: return nil
        }
        let number = isMinor ? minor[pitch] : major[pitch]
        let hue = hues[number - 1] / 360
        let color = Color(hue: hue, saturation: isMinor ? 0.32 : 0.62, brightness: isMinor ? 0.93 : 0.9)
        return Code(code: "\(number)\(isMinor ? "A" : "B")", color: color)
    }
}
