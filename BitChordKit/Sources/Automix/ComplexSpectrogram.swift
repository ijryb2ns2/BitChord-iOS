import Accelerate
import Foundation

/// A short-time Fourier transform that keeps the phase.
///
/// Automix's `VocalSpectrogram` throws the phase away, because a transition only needs to know
/// whether someone is singing. Separating voice from a record needs the whole complex frame: a mask
/// multiplies the *complex* bins, and the inverse only comes back to a listenable waveform if what
/// it reconstructs is the original phase with a smaller magnitude inside it.
///
/// Framing matches the analyzer's front end exactly — `torch.stft(center: true, pad_mode: "reflect")`
/// with a periodic Hann window, frame f centred on sample f × hop — so a mask the model produced for
/// that grid lands on the frames it was computed for. Get this wrong and the result is not "less
/// clean", it is time-shifted: half a vocal removed, half left behind, one hop late.
public struct ComplexSpectrogram: Sendable {
    /// Bin-major and flattened, the model's own layout: channel c, bin b, frame f at
    /// `(c * bins + b) * frames + f`.
    public var real: [Float]
    public var imag: [Float]
    public var frames: Int
    public var bins: Int
    /// The length of the padded signal the frames were cut from, so the inverse trims to it.
    public var paddedLength: Int

    public static let channels = 2
}

public enum ComplexSTFT {
    /// Periodic Hann, as `torch.hann_window(periodic=True)`: the divisor is `N`, not `N - 1`.
    static func hann(_ size: Int) -> [Float] {
        guard size > 1 else { return size == 1 ? [1] : [] }
        return (0..<size).map { n in
            Float(0.5 - 0.5 * cos(2 * Double.pi * Double(n) / Double(size)))
        }
    }

    /// Centred framing's mirror pad: `pad` samples on each side, reflected without repeating the
    /// edge sample (`torch`'s `reflect`).
    static func reflectPad(_ signal: [Float], by pad: Int) -> [Float] {
        guard pad > 0, !signal.isEmpty else { return signal }
        var out = [Float](repeating: 0, count: signal.count + 2 * pad)
        out[pad..<(pad + signal.count)] = signal[...]
        // Left: signal[1...pad] reversed.
        for i in 0..<pad {
            let source = min(i + 1, signal.count - 1)
            out[pad - 1 - i] = signal[source]
        }
        // Right: the last `pad` samples before the edge, reversed.
        for i in 0..<pad {
            let source = max(signal.count - 2 - i, 0)
            out[pad + signal.count + i] = signal[source]
        }
        return out
    }

    /// The complex frames of both channels, or nil when there is nothing to transform.
    public static func forward(left: [Float], right: [Float], sampleRate: Double = VocalSpectrogram.sampleRate) -> ComplexSpectrogram? {
        guard !left.isEmpty, left.count == right.count else { return nil }
        let size = VocalSpectrogram.fftSize
        let hop = VocalSpectrogram.hop
        let bins = size / 2 + 1
        let pad = size / 2
        let window = hann(size)

        var frames = 0
        if left.count + 2 * pad >= size { frames = (left.count + 2 * pad - size) / hop + 1 }
        guard frames > 0 else { return nil }

        var real = [Float](repeating: 0, count: 2 * bins * frames)
        var imag = [Float](repeating: 0, count: 2 * bins * frames)
        guard let setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .FORWARD) else { return nil }
        defer { vDSP_DFT_DestroySetup(setup) }

        var inReal = [Float](repeating: 0, count: size)
        var inImag = [Float](repeating: 0, count: size)
        var outReal = [Float](repeating: 0, count: size)
        var outImag = [Float](repeating: 0, count: size)

        for (channel, samples) in [left, right].enumerated() {
            let padded = reflectPad(samples, by: pad)
            for frame in 0..<frames {
                let start = frame * hop
                for n in 0..<size { inReal[n] = padded[start + n] * window[n] }
                for n in 0..<size { inImag[n] = 0 }
                vDSP_DFT_Execute(setup, inReal, inImag, &outReal, &outImag)
                for bin in 0..<bins {
                    let index = (channel * bins + bin) * frames + frame
                    real[index] = outReal[bin]
                    imag[index] = outImag[bin]
                }
            }
        }

        return ComplexSpectrogram(real: real, imag: imag, frames: frames, bins: bins,
                                  paddedLength: left.count + 2 * pad)
    }

    /// Both channels back as samples, trimmed to `originalLength`.
    ///
    /// Synthesis (Hann again) and its squared-window weight summed alongside, so the overlap-add
    /// divides out rather than doubling the level where frames meet.
    public static func inverse(_ spectrogram: ComplexSpectrogram, originalLength: Int) -> (left: [Float], right: [Float])? {
        let size = VocalSpectrogram.fftSize
        let hop = VocalSpectrogram.hop
        let bins = spectrogram.bins
        guard bins == size / 2 + 1, let setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .INVERSE) else { return nil }
        defer { vDSP_DFT_DestroySetup(setup) }
        let window = hann(size)
        let pad = size / 2

        var outputs: [[Float]] = []
        for channel in 0..<2 {
            var samples = [Float](repeating: 0, count: spectrogram.paddedLength)
            var weights = [Float](repeating: 0, count: spectrogram.paddedLength)
            var inReal = [Float](repeating: 0, count: size)
            var inImag = [Float](repeating: 0, count: size)
            var outReal = [Float](repeating: 0, count: size)
            var outImag = [Float](repeating: 0, count: size)
            for frame in 0..<spectrogram.frames {
                // Rebuild the whole spectrum from the half the model's grid covers: a real signal's
                // negative bins are the conjugate of the positive ones.
                for bin in 0..<bins {
                    let index = (channel * bins + bin) * spectrogram.frames + frame
                    inReal[bin] = spectrogram.real[index]
                    inImag[bin] = spectrogram.imag[index]
                    let mirror = (size - bin) % size
                    if bin > 0, mirror < size, mirror != bin {
                        inReal[mirror] = spectrogram.real[index]
                        inImag[mirror] = -spectrogram.imag[index]
                    }
                }
                vDSP_DFT_Execute(setup, inReal, inImag, &outReal, &outImag)
                let start = frame * hop
                for n in 0..<size {
                    let position = start + n
                    guard position < samples.count else { break }
                    samples[position] += outReal[n] * window[n]
                    weights[position] += window[n] * window[n]
                }
            }
            for i in samples.indices where weights[i] > 1e-6 { samples[i] /= weights[i] }
            // Trim the framing pad back off.
            let from = min(pad, samples.count)
            let to = min(pad + originalLength, samples.count)
            outputs.append(Array(samples[from..<to]))
        }
        return (outputs[0], outputs[1])
    }
}
