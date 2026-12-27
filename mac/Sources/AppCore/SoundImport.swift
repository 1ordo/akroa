// SPDX-License-Identifier: LicenseRef-Akroa
import AVFoundation
import Foundation

public struct SoundImportError: Error, LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

/// Turns a sound file into a finished recording, as if the app had recorded it:
/// one track in the app's own format, with its length and hash measured. The
/// source file is only read.
public enum SoundImport {
    /// Longer files are refused: this is for a clip, not an archive.
    public static let maxSeconds: Double = 4 * 3600

    public static func importFile(_ url: URL, mode: RecordingMode, into store: RecordingStore,
                                  now: Date = Date()) throws -> RecordingMeta {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw SoundImportError(message: "\(url.lastPathComponent) could not be read as sound.")
        }
        let input = file.processingFormat
        let seconds = Double(file.length) / input.sampleRate
        guard file.length > 0, seconds <= maxSeconds else {
            throw SoundImportError(message: seconds > maxSeconds
                ? "\(url.lastPathComponent) is longer than four hours."
                : "\(url.lastPathComponent) holds no sound.")
        }
        guard let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioSpec.sampleRate,
                                         channels: AVAudioChannelCount(AudioSpec.channels), interleaved: false),
              let converter = AVAudioConverter(from: input, to: output),
              let source = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 16_384),
              let target = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 32_768) else {
            throw SoundImportError(message: "\(url.lastPathComponent) is in a format that can't be converted.")
        }

        // The recording ends now and started its own length ago, so it sorts
        // where it was brought in.
        var meta = RecordingMeta(startedAt: now.addingTimeInterval(-seconds), mode: mode, source: .room)
        meta.tracks = [TrackInfo(name: .mic, file: RecordingStore.trackFileName(meta, .mic))]
        let trackURL = store.trackURL(meta, .mic)
        let writer = try TrackWriter(url: trackURL, syncInterval: 3600)
        do {
            var readError: Error?
            var ended = false
            while !ended {
                var failure: NSError?
                let status = converter.convert(to: target, error: &failure) { _, state in
                    // Reading past the end is an error to AVAudioFile, so stop before it.
                    source.frameLength = 0
                    if file.framePosition < file.length {
                        do { try file.read(into: source) } catch { readError = error }
                    }
                    if source.frameLength == 0 {
                        state.pointee = .endOfStream
                        return nil
                    }
                    state.pointee = .haveData
                    return source
                }
                if let error = readError ?? failure { throw error }
                if target.frameLength > 0, let data = target.floatChannelData {
                    try writer.append(Array(UnsafeBufferPointer(start: data[0], count: Int(target.frameLength))))
                }
                ended = status == .endOfStream || (status == .inputRanDry && target.frameLength == 0)
                if status == .error { throw SoundImportError(message: "\(url.lastPathComponent) could not be converted.") }
            }
            try writer.finish()
        } catch {
            writer.abandon()
            try? FileManager.default.removeItem(at: trackURL)
            throw (error as? SoundImportError) ?? SoundImportError(message: "\(url.lastPathComponent) could not be converted.")
        }

        store.measure(&meta)
        guard !meta.tracks.isEmpty else {
            throw SoundImportError(message: "\(url.lastPathComponent) holds no sound.")
        }
        meta.endedAt = now
        meta.state = .finished
        meta.endReason = .user
        try store.save(meta)
        return meta
    }
}
