//
//  MixStyles.swift
//  BitChordKit
//
//  Automix's ten transition styles, as data.
//
//  A port of the Android `playback/smart/MixStyles.kt` table (itself the desktop
//  `engine/styles.ts`), and kept as data on purpose: one renderer plays any of them, so a style is
//  a new entry here rather than new playback code. Each style is a set of lanes — the fader, the
//  three EQ bands, the two filter cutoffs, the echo send — for the outgoing and the incoming track,
//  each lane a few keyframes over the blend's 0…1 progress.
//
//  The lanes the iOS engine actually has are the fader and the two cutoffs: ``TransitionSpec``
//  takes a gain curve and filter keyframes per deck, and that is what ``MixStylePlan`` produces.
//  The EQ-band and echo lanes are carried here because the table is the shared definition, and the
//  renderer that will read them is the one that grows an EQ per deck. Leaving them out would make
//  this a different table than the phone's, which is the one thing a port must not be.
//

import Foundation
import Playback

public enum MixStyleID: String, CaseIterable, Sendable {
    case seam, crossfade, softLanding = "soft-landing", filterHandover = "filter-handover"
    case echoOut = "echo-out", bassSwap = "bass-swap", filterSweep = "filter-sweep"
    case earlyHandover = "early-handover", quickSwap = "quick-swap", beatEchoOut = "beat-echo-out"

    public init?(id: String) {
        guard let match = Self.allCases.first(where: { $0.rawValue == id }) else { return nil }
        self = match
    }
}

/// What a lane drives: the fader (0…1), the EQ bands (dB), the high-pass and low-pass cutoffs (Hz),
/// the echo send (0…1).
public enum MixLane: String, Sendable, CaseIterable {
    case gain, low, mid, high, hp, lp, echo
}

/// How a lane travels from the previous key to this one.
public enum MixEase: Sendable {
    case linear, easeIn, easeOut, sin, cos
}

/// One keyframe: `value` at blend progress `at` (0…1), reached from the key before along `ease`.
public struct MixKey: Sendable, Equatable {
    public var at: Double
    public var value: Double
    public var ease: MixEase

    public init(at: Double, value: Double, ease: MixEase = .linear) {
        self.at = at
        self.value = value
        self.ease = ease
    }
}

public struct MixStyle: Sendable, Identifiable {
    public var id: MixStyleID
    /// What the stats line calls it.
    public var name: String
    /// Needs both songs on one tempo: the incoming track is stretched onto the outgoing one.
    public var beatMatched: Bool
    /// Placed on the outgoing song's bars (needs its beat grid at the end), beat-matched or not.
    public var onGrid: Bool
    /// The blend's length in outgoing bars (on-grid styles), at most; shortened to fit.
    public var bars: Int?
    /// The fewest bars it still works in; below it the planner substitutes a shorter style.
    public var minBars: Int
    /// The blend's length in seconds for off-grid styles.
    public var seconds: Double?
    /// Where in the blend (0…1) the incoming song starts playing.
    public var inStartsAt: Double
    /// Where the bass changes hands (0…1), for the mix view; nil when it doesn't.
    public var bassSwapAt: Double?
    public var out: [MixLane: [MixKey]]
    public var into: [MixLane: [MixKey]]

    public var usesFilters: Bool {
        [MixLane.hp, MixLane.lp].contains { out[$0] != nil || into[$0] != nil }
    }

    public var echoes: Bool { out[.echo] != nil }

    /// Where the outgoing echo send closes again; nil without an echo.
    public var echoEndsAt: Double? { out[.echo]?.last?.at }
}

public enum MixStyles {
    /// Full close of an EQ band, in dB.
    public static let kill = -12.0
    public static let softKill = -9.0
    public static let openLow = 20.0
    public static let openHigh = 20_000.0

    static func key(_ at: Double, _ value: Double, _ ease: MixEase = .linear) -> MixKey {
        MixKey(at: at, value: value, ease: ease)
    }

    /// Equal-power gain cross over the whole blend.
    static let equalOut = [key(0, 1), key(1, 0, .cos)]
    static let equalIn = [key(0, 0), key(1, 1, .sin)]

    /// The bass changes hands over `width` of the blend, centred on `at`.
    static func bassSwapOut(_ at: Double, _ width: Double, _ depth: Double = kill) -> [MixKey] {
        [key(0, 0), key(at - width / 2, 0), key(at + width / 2, depth)]
    }

    static func bassSwapIn(_ at: Double, _ width: Double, _ depth: Double = kill) -> [MixKey] {
        [key(0, depth), key(at - width / 2, depth), key(at + width / 2, 0)]
    }

    /// Android's order, which is what the Settings list shows.
    public static let all: [MixStyleID: MixStyle] = {
        let styles: [MixStyle] = [
            // A gapless join: the next song starts as this one's sound ends.
            MixStyle(id: .seam, name: "gapless", beatMatched: false, onGrid: false, bars: nil, minBars: 0,
                     seconds: 0.08, inStartsAt: 0, bassSwapAt: nil,
                     out: [.gain: [key(0, 1), key(1, 0)]],
                     into: [.gain: [key(0, 0), key(1, 1)]]),
            MixStyle(id: .crossfade, name: "crossfade", beatMatched: false, onGrid: false, bars: nil, minBars: 0,
                     seconds: 8, inStartsAt: 0, bassSwapAt: nil,
                     out: [.gain: equalOut], into: [.gain: equalIn]),
            // For quiet, rubato or acoustic songs: this one rings out as it would on its own, the
            // next eases in under it and takes its lows only at the end.
            MixStyle(id: .softLanding, name: "soft landing", beatMatched: false, onGrid: false, bars: nil,
                     minBars: 0, seconds: 10, inStartsAt: 0, bassSwapAt: nil,
                     out: [.gain: [key(0, 1), key(0.6, 0.75), key(1, 0, .cos)]],
                     into: [.gain: [key(0, 0), key(1, 1, .easeIn)],
                            .low: [key(0, -6), key(0.7, -6), key(1, 0)]]),
            // Two tempi that can't be matched: placed on this song's phrase, it drains out through
            // a rising high-pass while the next opens from a low-pass.
            MixStyle(id: .filterHandover, name: "filter handover", beatMatched: false, onGrid: true, bars: 8,
                     minBars: 2, seconds: nil, inStartsAt: 0, bassSwapAt: 0.5,
                     out: [.gain: equalOut, .hp: [key(0, openLow), key(1, 1800)],
                           .low: bassSwapOut(0.5, 0.125)],
                     into: [.gain: equalIn, .lp: [key(0, 350), key(1, openHigh)],
                            .low: bassSwapIn(0.5, 0.125)]),
            // This song's last beats go into the echo and it thins and fades away under it; the next
            // starts on its own downbeat, at its own tempo, while the echo rings.
            MixStyle(id: .echoOut, name: "echo out", beatMatched: false, onGrid: true, bars: 4, minBars: 2,
                     seconds: nil, inStartsAt: 0.4, bassSwapAt: nil,
                     out: [.echo: [key(0, 0), key(0.25, 0), key(0.45, 0.8), key(0.65, 0)],
                           .gain: [key(0, 1), key(0.25, 1), key(0.45, 0.7), key(0.65, 0, .cos)],
                           .hp: [key(0, openLow), key(0.25, openLow), key(0.45, 400, .easeIn)]],
                     into: [.gain: [key(0, 0), key(0.4, 0), key(0.7, 1, .sin)],
                            .low: [key(0, kill), key(0.6, kill), key(0.8, 0)]]),
            // The classic: a long equal-power blend on one tempo, the bass swapped halfway.
            MixStyle(id: .bassSwap, name: "bass swap", beatMatched: true, onGrid: true, bars: 16, minBars: 8,
                     seconds: nil, inStartsAt: 0, bassSwapAt: 0.5,
                     out: [.gain: equalOut, .low: bassSwapOut(0.5, 0.0625),
                           .high: [key(0, 0), key(1, -8)]],
                     into: [.gain: equalIn, .low: bassSwapIn(0.5, 0.0625),
                            .high: [key(0, -8), key(1, 0)]]),
            // On one tempo: the next comes up through an opening low-pass in the first half, this
            // one leaves through a rising high-pass in the second.
            MixStyle(id: .filterSweep, name: "filter sweep", beatMatched: true, onGrid: true, bars: 8, minBars: 8,
                     seconds: nil, inStartsAt: 0, bassSwapAt: 0.5,
                     out: [.gain: [key(0, 1), key(0.5, 0.9), key(1, 0, .cos)],
                           .hp: [key(0, openLow), key(0.5, openLow), key(1, 1800, .easeIn)],
                           .low: bassSwapOut(0.5, 0.125)],
                     into: [.gain: [key(0, 0), key(0.5, 0.85, .sin), key(1, 1)],
                            .lp: [key(0, 400), key(0.6, openHigh, .easeOut)],
                            .low: bassSwapIn(0.5, 0.125)]),
            // On one tempo, for an incoming song that starts strong: it takes over in the first
            // third and this one's tail fades out under it.
            MixStyle(id: .earlyHandover, name: "early handover", beatMatched: true, onGrid: true, bars: 8,
                     minBars: 8, seconds: nil, inStartsAt: 0, bassSwapAt: 0.3,
                     out: [.gain: [key(0, 1), key(0.3, 0.8), key(1, 0, .cos)],
                           .low: bassSwapOut(0.3, 0.125),
                           .high: [key(0, 0), key(1, -10)]],
                     into: [.gain: [key(0, 0), key(0.3, 1, .sin)],
                            .low: bassSwapIn(0.3, 0.125)]),
            // On one tempo, short: for little room, or two vocals that mustn't overlap long.
            MixStyle(id: .quickSwap, name: "quick swap", beatMatched: true, onGrid: true, bars: 4, minBars: 1,
                     seconds: nil, inStartsAt: 0, bassSwapAt: 0.5,
                     out: [.gain: equalOut, .low: bassSwapOut(0.5, 0.2, softKill),
                           .mid: [key(0, 0), key(1, -6)]],
                     into: [.gain: equalIn, .low: bassSwapIn(0.5, 0.2, softKill)]),
            // On one tempo: this song's last beats go into the echo, in time with the next one,
            // which drops in under the echo with its bass.
            MixStyle(id: .beatEchoOut, name: "echo out on the beat", beatMatched: true, onGrid: true, bars: 4,
                     minBars: 2, seconds: nil, inStartsAt: 0, bassSwapAt: 0.5,
                     out: [.echo: [key(0, 0), key(0.3, 0), key(0.5, 0.75), key(0.6, 0)],
                           .gain: [key(0, 1), key(0.5, 1), key(0.6, 0, .easeIn)],
                           .hp: [key(0, openLow), key(0.3, openLow), key(0.55, 500, .easeIn)]],
                     into: [.gain: [key(0, 0), key(0.4, 0.3), key(0.6, 1, .sin)],
                            .low: [key(0, kill), key(0.45, kill), key(0.55, 0)]])
        ]
        return Dictionary(uniqueKeysWithValues: styles.map { ($0.id, $0) })
    }()

    public static func style(_ id: MixStyleID) -> MixStyle { all[id]! }

    /// A lane's resting value, where a style doesn't name it.
    public static func rest(_ lane: MixLane) -> Double {
        switch lane {
        case .gain: return 1
        case .low, .mid, .high: return 0
        case .hp: return openLow
        case .lp: return openHigh
        case .echo: return 0
        }
    }

    static func shape(_ ease: MixEase, _ u: Double) -> Double {
        switch ease {
        case .easeIn: return u * u
        case .easeOut: return 1 - (1 - u) * (1 - u)
        case .sin: return sin(u * .pi / 2)
        case .cos: return 1 - cos(u * .pi / 2)
        case .linear: return u
        }
    }

    /// A lane's value at blend progress `x` (0…1); before its first key it holds that key, after
    /// its last, the last. Filter cutoffs travel in references, not hertz: a linear sweep would sit
    /// near the top and then fall off a cliff.
    public static func laneValue(_ lane: MixLane, _ keys: [MixKey]?, _ x: Double) -> Double {
        guard let keys, !keys.isEmpty else { return rest(lane) }
        if x <= keys[0].at { return keys[0].value }
        for i in 1..<keys.count {
            let a = keys[i - 1]
            let b = keys[i]
            if x > b.at { continue }
            let span = b.at - a.at
            let u = span > 0 ? shape(b.ease, (x - a.at) / span) : 1
            if lane == .hp || lane == .lp {
                return exp(log(a.value) + (log(b.value) - log(a.value)) * u)
            }
            return a.value + (b.value - a.value) * u
        }
        return keys[keys.count - 1].value
    }

    /// The style's outgoing (or incoming) `lane` at `x`.
    public static func value(_ style: MixStyle, outgoing: Bool, lane: MixLane, x: Double) -> Double {
        laneValue(lane, (outgoing ? style.out : style.into)[lane], x)
    }
}

/// A chosen style turned into what the engine actually runs.
///
/// The planner still owns the *timing*: it is the only thing that knows where the outgoing song can
/// be left without cutting it short. The style owns the *shape* of the blend inside that window —
/// which is the split Android's scheduler makes too, so the same style sounds the same on both.
public enum MixStylePlan {
    public static let sampleCount = 24

    /// `style` laid over `overlap` seconds starting at `startTime`.
    public static func transition(
        style: MixStyle,
        startTime: TimeInterval,
        overlap: TimeInterval,
        incomingCueTime: TimeInterval = 0,
        incomingRate: Double = 1,
        markerVisible: Bool = false
    ) -> TransitionSpec {
        TransitionSpec(
            startTime: startTime,
            overlap: overlap,
            incomingCueTime: incomingCueTime,
            incomingRate: incomingRate,
            outgoingGain: gainCurve(style.out[.gain] ?? MixStyles.equalOut),
            incomingGain: gainCurve(style.into[.gain] ?? MixStyles.equalIn),
            filters: filterAutomation(style),
            markerVisible: markerVisible
        )
    }

    static func gainCurve(_ keys: [MixKey]) -> TransitionGainCurve {
        .keyframes(keys.map { TransitionGainKeyframe(progress: $0.at, gain: Float($0.value)) })
    }

    /// Both decks' cutoffs, sampled off the style's own lanes. Sampling rather than handing over the
    /// keys keeps one interpolation in charge (``TransitionFilterAutomation`` glides cutoffs
    /// geometrically, which is what the lanes do too) — and every lane is already eased, so a
    /// coarse grid is enough.
    static func filterAutomation(_ style: MixStyle) -> TransitionFilterAutomation {
        guard style.usesFilters else { return .none }
        return .keyframes(incoming: cutoffs(style, outgoing: false), outgoing: cutoffs(style, outgoing: true))
    }

    static func cutoffs(_ style: MixStyle, outgoing: Bool) -> [TransitionFilterKeyframe] {
        (0...sampleCount).map { step in
            let x = Double(step) / Double(sampleCount)
            return TransitionFilterKeyframe(
                progress: x,
                cutoffs: TransitionFilterCutoffs(
                    lowPassHz: Float(MixStyles.value(style, outgoing: outgoing, lane: .lp, x: x)),
                    highPassHz: Float(MixStyles.value(style, outgoing: outgoing, lane: .hp, x: x))
                )
            )
        }
    }
}
