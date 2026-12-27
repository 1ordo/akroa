// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest
@testable import AppCore

final class ToneSpectrumTests: XCTestCase {
    private func decibels(_ amplitude: Double) -> Double { 20 * log10(max(amplitude, 1e-9)) }

    func testAToneThatPlaysForPartOfTheTrackReadsAtItsOwnLevel() {
        // One second of silence, five of an 880 Hz tone at 0.1 that fades in
        // and out over 50 ms as the tone player does, one of silence.
        var tone = Tone.sine(880, seconds: 5, amplitude: 0.1)
        for i in 0..<2400 {
            let fade = Float(i) / 2400
            tone[i] *= fade
            tone[tone.count - 1 - i] *= fade
        }
        let track = Tone.silence(seconds: 1) + tone + Tone.silence(seconds: 1)
        let spectrum = ToneSpectrum(track)
        XCTAssertEqual(decibels(spectrum.loudest(near: 880)), -20, accuracy: 0.5)
        XCTAssertLessThan(decibels(spectrum.loudest(near: 1320)), -80)
        XCTAssertLessThan(decibels(spectrum.remainder(excluding: [880, 1320])), -70)
    }

    func testOtherSoundShowsUpInTheRemainder() {
        // The tone plus quieter "music": two other notes at 0.02.
        let tone = Tone.sine(880, seconds: 4, amplitude: 0.1)
        let a = Tone.sine(440, seconds: 4, amplitude: 0.02)
        let b = Tone.sine(2500, seconds: 4, amplitude: 0.02)
        let track = zip(tone, zip(a, b)).map { $0 + $1.0 + $1.1 }
        let spectrum = ToneSpectrum(track)
        XCTAssertEqual(decibels(spectrum.loudest(near: 880)), -20, accuracy: 0.5)
        // Two sines at 0.02 have the power of one at 0.028, which is -31 dBFS.
        XCTAssertEqual(decibels(spectrum.remainder(excluding: [880])), -31, accuracy: 1)
    }

    func testATrackShorterThanOneFrameMeasuresAsSilence() {
        let spectrum = ToneSpectrum(Tone.sine(880, seconds: 0.01))
        XCTAssertEqual(spectrum.loudest(near: 880), 0)
        XCTAssertEqual(spectrum.remainder(excluding: []), 0)
    }
}
