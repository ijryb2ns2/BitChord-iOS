//
//  KaraokeSeparator.swift
//  BitChordKit
//
//  Karaoke's instrumental, made by real separation rather than by turning the picture off.
//
//  ducking (fading the whole mix down while the vocal is there) keeps the beat but leaves the
//  voice faintly audible under it, which is exactly the thing a listener notices. So the vocal is
//  removed in the frequency domain instead: open-unmix's mask says how much of every bin belongs to
//  the voice, that fraction is subtracted from the complex frame, and the remaining frames are put
//  back together as audio. What plays under the lyric line is the record with the singer taken out.
//
//  Whole songs do not fit the model at once. It takes a fixed 960 frames, so the track is walked in
//  overlapping windows and each window's mask is crossfaded into the last, which keeps the seams
//  from being audible as clicks.
//

import AVFoundation
import Foundation
import os

public enum KaraokeError: Error, Equatable, Sendable {
    /// AVFoundation did not decode the track, or the track is too short to frame.
    case undecodable
    /// The vocal model is not downloaded.
    case missingModel
    /// A rate the model does not run at, so a mask would land on the wrong timeline.
    case unsupportedSampleRate(Double)
    /// The model declined (its runtime is unavailable, or the window exceeded its width).
    case modelUnavailable
    case writeFailed(String)
    case cancelled
}

/// Runs karaoke separation for one track at a time and caches the result.
public actor KaraokeSeparator {
    private static let logger = Logger(subsystem: "com.music.bitchord", category: "Karaoke")

    /// The window the audio is walked in, in STFT frames. Under the model's 960 so a window
    /// always fits, with enough headroom for the reflect pad at either end.
    private static let windowFrames = 900
    /// Overlap between windows. The mask changes across it, so it gets blended rather than cut.
    private static let overlapFrames = 180

    private let tracker = VocalTracker(threads: { ProcessInfo.processInfo.activeProcessorCount })
    private var current: Task<URL, Error>?
    private var currentVideoID: String?

    public init() {}

    /// The instrumental for `videoId`, separated from `audio` (a local copy of the track) if it is
    /// not already cached.
    ///
    /// `progress` is called on an arbitrary thread with values in 0…1. Separation of a four-minute
    /// track is tens of seconds of CPU, so the caller is expected to keep the UI honest while it
    /// runs — and to keep playing the plain mix with the vocal ducked until it returns.
    public func separate(
        videoId: String,
        audio: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        if let cached = KaraokeStore.cachedStem(for: videoId) { return cached }
        if let current, currentVideoID == videoId { return try await current.value }

        let task = Task<URL, Error> {
            try await self.render(videoId: videoId, audio: audio, progress: progress)
        }
        current = task
        currentVideoID = videoId
        defer {
            current = nil
            currentVideoID = nil
        }
        return try await task.value
    }

    /// Stops the running pass, if any. Its file is not left half-written in the cache: the write
    /// goes to a temporary name and only becomes the cache entry once it is complete.
    public func cancel() {
        current?.cancel()
        current = nil
        currentVideoID = nil
    }

    public var isRunning: Bool { current != nil }

    // MARK: - The pass

    private func render(
        videoId: String,
        audio: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        guard AnalyzerModelStore.hasVocalsModel else { throw KaraokeError.missingModel }
        progress(0)

        guard let pcm = await AutomixAudioDecoder.decodeStereo(
            audio,
            abort: { Task.isCancelled }
        ) else { throw KaraokeError.undecodable }

        guard abs(pcm.sampleRate - VocalSpectrogram.sampleRate) < 0.5 else {
            throw KaraokeError.unsupportedSampleRate(pcm.sampleRate)
        }
        guard pcm.left.count > VocalSpectrogram.fftSize else { throw KaraokeError.undecodable }

        let hop = VocalSpectrogram.hop
        let window = Self.windowFrames * hop
        let overlap = Self.overlapFrames * hop
        let step = window - overlap
        let total = pcm.left.count

        var outLeft = [Float](repeating: 0, count: total)
        var outRight = [Float](repeating: 0, count: total)
        var weight = [Float](repeating: 0, count: total)

        var start = 0
        while start < total {
            try Task.checkCancellation()
            let end = min(start + window, total)
            let length = end - start

            // A tail shorter than one frame cannot be transformed; the earlier window already
            // covered it.
            if length < VocalSpectrogram.fftSize { break }

            var left = Array(pcm.left[start..<end])
            var right = Array(pcm.right[start..<end])
            // Pad the last window out to the full window so the framing is identical to every
            // other one; the extra samples are trimmed back off below.
            if length < window {
                left.append(contentsOf: [Float](repeating: 0, count: window - length))
                right.append(contentsOf: [Float](repeating: 0, count: window - length))
            }

            let span = Double(total)
            progress(min(0.95, 0.05 + 0.9 * Double(start) / span))

            guard let spectrogram = ComplexSTFT.forward(left: left, right: right, sampleRate: pcm.sampleRate), spectrogram.frames <= VocalTracker.fixedFrames
            else { throw KaraokeError.modelUnavailable }

            guard let mask = tracker.mask(left: left, right: right, sampleRate: pcm.sampleRate) else {
                throw KaraokeError.modelUnavailable
            }
            guard mask.count == spectrogram.real.count else { throw KaraokeError.modelUnavailable }

            // Instrumental = the frame with the voiced part taken out. The mask is the vocal's
            // share, so the remainder is `1 - mask`; keeping the original phase is what makes the
            // result sound like the record rather than like filtered noise.
            var instrumental = spectrogram
            for index in instrumental.real.indices {
                let keep = 1 - min(max(mask[index], 0), 1)
                instrumental.real[index] *= keep
                instrumental.imag[index] *= keep
            }

            guard let rendered = ComplexSTFT.inverse(instrumental, originalLength: length) else {
                throw KaraokeError.modelUnavailable
            }

            // Crossfade into what is already there: the first window fades in over its second half,
            // later ones fade out into the overlap and in after it.
            for i in 0..<length {
                let position = start + i
                guard position < total else { break }
                var gain: Float = 1
                if start > 0, i < overlap { gain = Float(i) / Float(overlap) }
                let remaining = total - position
                if remaining < overlap { gain *= Float(remaining) / Float(overlap) }
                outLeft[position] += rendered.left[i] * gain
                outRight[position] += rendered.right[i] * gain
                weight[position] += gain
            }

            if end == total { break }
            start += step
        }

        progress(0.96)
        try Task.checkCancellation()

        for i in outLeft.indices where weight[i] > 1e-4 {
            outLeft[i] /= weight[i]
            outRight[i] /= weight[i]
        }

        let destination = KaraokeStore.stemURL(for: videoId)
        _ = try KaraokeStore.ensureDirectory()
        let temporary = destination
            .deletingPathExtension()
            .appendingPathExtension("partial.m4a")
        try? FileManager.default.removeItem(at: temporary)
        do {
            try await Self.writeM4A(left: outLeft, right: outRight, sampleRate: pcm.sampleRate, to: temporary)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            throw KaraokeError.writeFailed(error.localizedDescription)
        }
        progress(1)
        Self.logger.info("Separated \(videoId, privacy: .public) — \(KaraokeStore.bytesOnDisk() / 1_048_576) MB cached")
        return destination
    }

    // MARK: - Encoding

    /// Writes interleaved stereo as AAC in an `.m4a`.
    ///
    /// AAC rather than the decoded PCM: an hour of stereo float is gigabytes, and the instrumental
    /// is played back through the same engine as everything else, so it only has to sound right.
    /// The PCM handed to the encoder is interleaved because that is what the format description
    /// describes — a non-interleaved buffer under an interleaved description encodes as noise.
    static func writeM4A(left: [Float], right: [Float], sampleRate: Double, to url: URL) async throws {
        let frames = min(left.count, right.count)
        guard frames > 0 else { throw KaraokeError.undecodable }

        let writer = AVAssetWriter(contentType: .mpeg4Movie)
        writer.outputFileTypeProfile = AVFileTypeProfile(rawValue: "com.apple.m4a-audio")
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000,
        ])
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw KaraokeError.writeFailed("AVAssetWriter refused the audio input") }
        writer.add(input)
        guard writer.startWriting() else {
            throw KaraokeError.writeFailed(writer.error?.localizedDescription ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: .zero)

        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
            mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format
        )
        guard status == noErr, let format else { throw KaraokeError.writeFailed("no audio format description") }

        let chunk = 4_096
        var written = 0
        while written < frames {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            let count = min(chunk, frames - written)
            var interleaved = [Float](repeating: 0, count: count * 2)
            for frame in 0..<count {
                interleaved[frame * 2] = left[written + frame]
                interleaved[frame * 2 + 1] = right[written + frame]
            }
            let bytes = count * 8
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(
                allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0,
                blockBufferOut: &block
            )
            guard let block else { throw KaraokeError.writeFailed("no block buffer") }
            let copied = interleaved.withUnsafeBytes { raw in
                CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block,
                                              offsetIntoDestination: 0, dataLength: bytes)
            }
            guard copied == noErr else { throw KaraokeError.writeFailed("block fill failed") }

            var sample: CMSampleBuffer?
            let made = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
                presentationTimeStamp: CMTime(value: CMTimeValue(written), timescale: CMTimeScale(sampleRate)),
                packetDescriptions: nil, sampleBufferOut: &sample
            )
            guard made == noErr, let sample, input.append(sample) else {
                throw KaraokeError.writeFailed(writer.error?.localizedDescription ?? "append failed")
            }
            written += count
        }

        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw KaraokeError.writeFailed(error.localizedDescription) }
        guard writer.status == .completed else {
            throw KaraokeError.writeFailed("writer ended in \(writer.status.rawValue)")
        }
    }
}
