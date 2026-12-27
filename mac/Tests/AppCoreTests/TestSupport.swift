// SPDX-License-Identifier: LicenseRef-Akroa
import AVFoundation
import XCTest
@testable import AppCore

enum Tone {
    /// A sine wave at the track rate. Generated, so no one is recorded.
    static func sine(_ frequency: Double, seconds: Double, amplitude: Float = 0.3, rate: Double = AudioSpec.sampleRate) -> [Float] {
        let count = Int(seconds * rate)
        return (0..<count).map { amplitude * Float(sin(2 * Double.pi * frequency * Double($0) / rate)) }
    }

    static func silence(seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * AudioSpec.sampleRate))
    }

    /// Strength of one frequency in a signal (Goertzel), as an amplitude.
    static func strength(of frequency: Double, in samples: [Float], rate: Double = AudioSpec.sampleRate) -> Double {
        guard !samples.isEmpty else { return 0 }
        let w = 2 * Double.pi * frequency / rate
        let coeff = 2 * cos(w)
        var s1 = 0.0, s2 = 0.0
        for x in samples {
            let s0 = Double(x) + coeff * s1 - s2
            s2 = s1
            s1 = s0
        }
        let power = s1 * s1 + s2 * s2 - coeff * s1 * s2
        return 2 * sqrt(max(power, 0)) / Double(samples.count)
    }

    /// Decodes an AAC file back to mono samples at the track rate.
    static func decode(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
        try file.read(into: buffer)
        guard let data = buffer.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
    }
}

func temporaryFolder(_ test: XCTestCase) -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("akroa-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
}

/// Writes generated sound to a track file through the real encoder.
@discardableResult
func writeTrack(_ url: URL, _ samples: [Float]) throws -> TrackWriter {
    let writer = try TrackWriter(url: url)
    var offset = 0
    while offset < samples.count {
        let end = min(samples.count, offset + 4800)
        try writer.append(Array(samples[offset..<end]))
        offset = end
    }
    try writer.finish()
    return writer
}
