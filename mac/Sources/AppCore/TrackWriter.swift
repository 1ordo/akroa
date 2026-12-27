// SPDX-License-Identifier: LicenseRef-Akroa
import AVFoundation
import CryptoKit
import Foundation

/// Encodes mono Float32 at the track rate to AAC and appends each packet to an
/// ADTS file as it is produced. Not thread-safe: use from one queue.
public final class TrackWriter {
    public let url: URL
    public private(set) var framesWritten = 0
    public private(set) var bytesWritten: Int64 = 0

    private let handle: FileHandle
    private let converter: AVAudioConverter
    private let pcmFormat: AVAudioFormat
    private let aacFormat: AVAudioFormat
    private let output: AVAudioCompressedBuffer
    private var fifo: [Float] = []
    private var lastSync = Date()
    private var closed = false
    /// How often written sound is forced to disk. A power cut loses at most this.
    private let syncInterval: TimeInterval

    public init(url: URL, syncInterval: TimeInterval = 2) throws {
        self.url = url
        self.syncInterval = syncInterval
        pcmFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioSpec.sampleRate,
                                  channels: AVAudioChannelCount(AudioSpec.channels), interleaved: false)!
        var description = AudioStreamBasicDescription(
            mSampleRate: AudioSpec.sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: UInt32(AudioSpec.framesPerPacket), mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(AudioSpec.channels), mBitsPerChannel: 0, mReserved: 0)
        guard let aac = AVAudioFormat(streamDescription: &description),
              let converter = AVAudioConverter(from: pcmFormat, to: aac) else {
            throw CoreAudioError(what: "Creating the AAC encoder", status: -1)
        }
        converter.bitRate = AudioSpec.bitRate
        aacFormat = aac
        self.converter = converter
        output = AVAudioCompressedBuffer(format: aac, packetCapacity: 8,
                                         maximumPacketSize: max(converter.maximumOutputPacketSize, 2048))
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    public var durationMs: Int64 {
        Int64((Double(framesWritten * AudioSpec.framesPerPacket) / AudioSpec.sampleRate * 1000).rounded())
    }

    public func append(_ samples: [Float]) throws {
        guard !closed else { return }
        fifo.append(contentsOf: samples)
        var offset = 0
        while fifo.count - offset >= AudioSpec.framesPerPacket {
            try encode(Array(fifo[offset..<offset + AudioSpec.framesPerPacket]), end: false)
            offset += AudioSpec.framesPerPacket
        }
        if offset > 0 { fifo.removeFirst(offset) }
        if Date().timeIntervalSince(lastSync) >= syncInterval { try sync() }
    }

    public func sync() throws {
        try handle.synchronize()
        lastSync = Date()
    }

    /// Writes what is left, pads the last packet with silence, and closes the file.
    public func finish() throws {
        guard !closed else { return }
        closed = true
        if !fifo.isEmpty {
            fifo.append(contentsOf: [Float](repeating: 0, count: AudioSpec.framesPerPacket - fifo.count))
            try encode(fifo, end: false)
            fifo = []
        }
        try encode([], end: true)
        try handle.synchronize()
        try handle.close()
    }

    /// Closes the file without flushing the encoder. For a part being thrown away.
    public func abandon() {
        guard !closed else { return }
        closed = true
        try? handle.close()
    }

    private func encode(_ block: [Float], end: Bool) throws {
        var pending: AVAudioPCMBuffer?
        if !block.isEmpty {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(block.count)) else { return }
            buffer.frameLength = AVAudioFrameCount(block.count)
            block.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: block.count) }
            pending = buffer
        }
        // `.haveData` means the output buffer filled and more may be waiting, so
        // ask again. The other statuses mean the encoder has given all it can.
        var status = AVAudioConverterOutputStatus.haveData
        var rounds = 0
        while status == .haveData, rounds < 64 {
            rounds += 1
            var error: NSError?
            status = converter.convert(to: output, error: &error) { _, outStatus in
                if let buffer = pending {
                    pending = nil
                    outStatus.pointee = .haveData
                    return buffer
                }
                outStatus.pointee = end ? .endOfStream : .noDataNow
                return nil
            }
            if status == .error {
                throw error ?? CoreAudioError(what: "Encoding AAC", status: -1)
            }
            let produced = output.packetCount
            try writePackets()
            if produced == 0 { break }
        }
    }

    private func writePackets() throws {
        let count = Int(output.packetCount)
        guard count > 0, let descriptions = output.packetDescriptions else { return }
        var chunk = Data()
        for i in 0..<count {
            let d = descriptions[i]
            let size = Int(d.mDataByteSize)
            guard size > 0 else { continue }
            chunk.append(contentsOf: ADTS.header(payloadSize: size))
            chunk.append(Data(bytes: output.data.advanced(by: Int(d.mStartOffset)), count: size))
            framesWritten += 1
        }
        try handle.write(contentsOf: chunk)
        bytesWritten += Int64(chunk.count)
        output.packetCount = 0
        output.byteLength = 0
    }
}

public enum FileHash {
    /// SHA-256 of a file as lowercase hex, read in pieces.
    public static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func size(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }
}
