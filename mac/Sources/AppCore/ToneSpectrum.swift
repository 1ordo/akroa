// SPDX-License-Identifier: LicenseRef-Akroa
import Accelerate
import Foundation

/// Measures tones in a recorded track, for the sound check.
/// Short-time spectra of a track: 4096 samples at a time, half overlapped.
public struct ToneSpectrum {
    public static let size = 4096
    /// Power per bin for each frame, scaled so a sine of amplitude A that
    /// sits on a bin shows A squared there.
    public private(set) var frames: [[Float]] = []

    public init(_ samples: [Float]) {
        let size = ToneSpectrum.size
        guard samples.count >= size, let setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .FORWARD) else { return }
        defer { vDSP_DFT_DestroySetup(setup) }
        var window = [Float](repeating: 0, count: size)
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_DENORM))
        let zeros = [Float](repeating: 0, count: size)
        var block = [Float](repeating: 0, count: size)
        var re = [Float](repeating: 0, count: size)
        var im = [Float](repeating: 0, count: size)
        var start = 0
        while start + size <= samples.count {
            samples.withUnsafeBufferPointer { vDSP_vmul($0.baseAddress! + start, 1, window, 1, &block, 1, vDSP_Length(size)) }
            vDSP_DFT_Execute(setup, block, zeros, &re, &im)
            var power = [Float](repeating: 0, count: size / 2)
            // A Hann window halves a sine's height: amplitude is 4|X|/N.
            let scale = 16 / Float(size * size)
            for k in 0..<size / 2 { power[k] = (re[k] * re[k] + im[k] * im[k]) * scale }
            frames.append(power)
            start += size / 2
        }
    }

    private func bin(_ frequency: Double) -> Int {
        Int((frequency / AudioSpec.sampleRate * Double(ToneSpectrum.size)).rounded())
    }

    /// The highest amplitude seen within two bins of `frequency`.
    public func loudest(near frequency: Double) -> Double {
        let center = bin(frequency)
        var best: Float = 0
        for frame in frames {
            for k in max(0, center - 2)...min(frame.count - 1, center + 2) { best = max(best, frame[k]) }
        }
        return Double(best.squareRoot())
    }

    /// The average level of everything except the given frequencies, as the
    /// amplitude of a sine with the same power. An average, because the
    /// moment a tone starts or stops spreads a little energy across the
    /// spectrum, and one such frame should not read as other sound.
    public func remainder(excluding frequencies: [Double]) -> Double {
        guard !frames.isEmpty else { return 0 }
        let cut = Set(frequencies.flatMap { f in (bin(f) - 12)...(bin(f) + 12) })
        var total: Float = 0
        for frame in frames {
            for k in 1..<frame.count where !cut.contains(k) { total += frame[k] }
        }
        // Hann spreads a sine over neighbouring bins: their powers add to 1.5 times its own.
        return Double((total / Float(frames.count) / 1.5).squareRoot())
    }
}
