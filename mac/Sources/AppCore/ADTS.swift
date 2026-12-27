// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation

/// AAC in ADTS: every frame starts with its own 7-byte header, so a file that
/// stops mid-write still plays up to its last whole frame, and cutting sound
/// off the end is a truncate at a frame boundary.
public enum ADTS {
    public static let headerSize = 7
    private static let sampleRates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    /// Header for one AAC-LC frame of `payloadSize` bytes.
    public static func header(payloadSize: Int, sampleRate: Int = Int(AudioSpec.sampleRate), channels: Int = AudioSpec.channels) -> [UInt8] {
        let frameLength = payloadSize + headerSize
        let profile = 1 // AAC-LC: audio object type 2, minus one
        let rateIndex = sampleRates.firstIndex(of: sampleRate) ?? 3
        var h = [UInt8](repeating: 0, count: headerSize)
        h[0] = 0xFF
        h[1] = 0xF1 // MPEG-4, layer 0, no CRC
        h[2] = UInt8((profile << 6) | (rateIndex << 2) | (channels >> 2))
        h[3] = UInt8(((channels & 3) << 6) | (frameLength >> 11))
        h[4] = UInt8((frameLength >> 3) & 0xFF)
        h[5] = UInt8(((frameLength & 7) << 5) | 0x1F)
        h[6] = 0xFC
        return h
    }

    public struct Scan: Equatable, Sendable {
        /// Whole frames found from the start of the file.
        public var frames: Int
        /// Bytes those frames take. Anything after is a torn frame or junk.
        public var validBytes: Int64
        public var fileBytes: Int64

        public var durationMs: Int64 {
            Int64((Double(frames * AudioSpec.framesPerPacket) / AudioSpec.sampleRate * 1000).rounded())
        }
        public var isTorn: Bool { validBytes != fileBytes }
    }

    /// Walks the frame headers. Cheap: the file is mapped, only headers are read.
    public static func scan(_ url: URL) throws -> Scan {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        var scan = Scan(frames: 0, validBytes: 0, fileBytes: Int64(data.count))
        scan.validBytes = Int64(walk(data, upTo: .max).offset)
        scan.frames = walk(data, upTo: .max).frames
        return scan
    }

    private static func walk(_ data: Data, upTo maxFrames: Int) -> (frames: Int, offset: Int) {
        var offset = 0
        var frames = 0
        let count = data.count
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            while frames < maxFrames, offset + headerSize <= count {
                guard p[offset] == 0xFF, p[offset + 1] & 0xF6 == 0xF0 else { break }
                let length = (Int(p[offset + 3] & 0x03) << 11) | (Int(p[offset + 4]) << 3) | (Int(p[offset + 5]) >> 5)
                guard length >= headerSize, offset + length <= count else { break }
                offset += length
                frames += 1
            }
        }
        return (frames, offset)
    }

    /// Cuts the file to its first `frames` whole frames. Returns the new scan.
    @discardableResult
    public static func truncate(_ url: URL, keepingFrames frames: Int) throws -> Scan {
        let keep: Int
        let kept: Int
        do {
            let data = try Data(contentsOf: url, options: .alwaysMapped)
            let w = walk(data, upTo: max(0, frames))
            keep = w.offset
            kept = w.frames
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(keep))
        try handle.synchronize()
        return Scan(frames: kept, validBytes: Int64(keep), fileBytes: Int64(keep))
    }

    /// Drops a torn last frame, if any.
    @discardableResult
    public static func repair(_ url: URL) throws -> Scan {
        let s = try scan(url)
        guard s.isTorn else { return s }
        return try truncate(url, keepingFrames: s.frames)
    }

    public static func frames(forMs ms: Int64) -> Int {
        Int((Double(ms) / 1000 * AudioSpec.sampleRate / Double(AudioSpec.framesPerPacket)).rounded(.down))
    }
}
