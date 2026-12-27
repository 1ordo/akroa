// SPDX-License-Identifier: LicenseRef-Akroa
import Accelerate
import XCTest
@testable import AppCore

/// The canceller against made-up rooms. Every signal here is generated.
final class EchoCancellerTests: XCTestCase {
    private let block = AudioSpec.blockSize

    /// Repeatable noise, so a failing run can be run again.
    private struct Noise {
        var state: UInt64
        mutating func next() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(Int64(bitPattern: state >> 11) % 2_000_001) / 1_000_000 - 1
        }
        mutating func samples(_ count: Int, amplitude: Float) -> [Float] {
            (0..<count).map { _ in amplitude * next() }
        }
    }

    /// Noise shaped like talking: bursts with pauses, and most energy low down.
    private func speechLike(seconds: Double, seed: UInt64, amplitude: Float = 0.25) -> [Float] {
        var noise = Noise(state: seed)
        let count = Int(seconds * 48_000)
        var out = [Float](repeating: 0, count: count)
        var low: Float = 0
        for i in 0..<count {
            low += 0.12 * (noise.next() - low)
            let t = Double(i) / 48_000
            let syllable = Float(max(0, sin(2 * Double.pi * 3.1 * t)))
            let phrase: Float = sin(2 * Double.pi * 0.37 * t) > -0.3 ? 1 : 0
            out[i] = amplitude * 4 * low * syllable * phrase
        }
        return out
    }

    /// A speaker to microphone path: a delay, then a decaying tail.
    private func room(delayMs: Double, tailMs: Double = 60, gain: Float = 0.6, seed: UInt64 = 7) -> [Float] {
        var noise = Noise(state: seed)
        let delay = Int(delayMs * 48)
        let tail = Int(tailMs * 48)
        var taps = [Float](repeating: 0, count: delay + tail)
        taps[delay] = gain
        for i in 1..<tail {
            taps[delay + i] = gain * 0.5 * noise.next() * Float(exp(-Double(i) / Double(tail) * 5))
        }
        return taps
    }

    private func convolve(_ signal: [Float], _ taps: [Float]) -> [Float] {
        // vDSP correlates, so the taps are walked backwards to convolve.
        let padded = [Float](repeating: 0, count: taps.count - 1) + signal
        var out = [Float](repeating: 0, count: signal.count)
        taps.withUnsafeBufferPointer { t in
            vDSP_conv(padded, 1, t.baseAddress! + taps.count - 1, -1, &out, 1,
                      vDSP_Length(signal.count), vDSP_Length(taps.count))
        }
        return out
    }

    private func run(_ canceller: EchoCanceller, mic: [Float], reference: [Float]) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(mic.count)
        var i = 0
        while i + block <= mic.count {
            out += canceller.process(mic: Array(mic[i..<i + block]), reference: Array(reference[i..<i + block]))
            i += block
        }
        return out
    }

    private func power(_ samples: ArraySlice<Float>) -> Double {
        samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(samples.count, 1))
    }

    private func decibels(_ a: Double, over b: Double) -> Double { 10 * log10(a / max(b, 1e-20)) }

    private func last(_ seconds: Double, of samples: [Float]) -> ArraySlice<Float> {
        samples.suffix(Int(seconds * 48_000))
    }

    func testRemovesEchoOfNoise() {
        var noise = Noise(state: 1)
        let far = noise.samples(48_000 * 6, amplitude: 0.2)
        let mic = convolve(far, room(delayMs: 35))
        let out = run(EchoCanceller(), mic: mic, reference: far)
        let removed = decibels(power(last(1, of: mic)), over: power(last(1, of: out)))
        print("measured: echo of noise reduced by \(removed) dB")
        XCTAssertGreaterThan(removed, 25, "echo of noise reduced by \(removed) dB")
    }

    func testRemovesEchoOfSpeechLikeSound() {
        let far = speechLike(seconds: 12, seed: 2)
        let mic = convolve(far, room(delayMs: 60, tailMs: 90))
        let out = run(EchoCanceller(), mic: mic, reference: far)
        let removed = decibels(power(last(4, of: mic)), over: power(last(4, of: out)))
        print("measured: echo of speech-like sound reduced by \(removed) dB")
        XCTAssertGreaterThan(removed, 18, "echo of speech-like sound reduced by \(removed) dB")
    }

    func testLongDelayStillInsideTheFilter() {
        let far = speechLike(seconds: 12, seed: 3)
        let mic = convolve(far, room(delayMs: 180, tailMs: 40))
        let out = run(EchoCanceller(), mic: mic, reference: far)
        let removed = decibels(power(last(4, of: mic)), over: power(last(4, of: out)))
        print("measured: echo with a 180 ms delay reduced by \(removed) dB")
        XCTAssertGreaterThan(removed, 15, "echo with a 180 ms delay reduced by \(removed) dB")
    }

    func testYourVoiceSurvivesTalkingOverTheCall() {
        // Eight seconds of far end alone, then four with a near voice on top.
        let far = speechLike(seconds: 12, seed: 4)
        let echo = convolve(far, room(delayMs: 35))
        let voice = Tone.silence(seconds: 8) + Tone.sine(730, seconds: 4, amplitude: 0.15)
        let mic = zip(echo, voice).map { $0 + $1 }
        let out = run(EchoCanceller(), mic: mic, reference: far)

        let during = (48_000 * 9)..<(48_000 * 12)
        let kept = Tone.strength(of: 730, in: Array(out[during])) / Tone.strength(of: 730, in: Array(mic[during]))
        print("measured: near voice changed by \(20 * log10(kept)) dB")
        XCTAssertEqual(20 * log10(kept), 0, accuracy: 1, "near voice changed by \(20 * log10(kept)) dB")

        // What is left besides the voice is the echo that got through.
        let residual = zip(out[during], voice[during]).map { $0 - $1 }
        let removed = decibels(power(echo[during]), over: power(residual[...]))
        print("measured: echo under double talk reduced by \(removed) dB")
        XCTAssertGreaterThan(removed, 12, "echo under double talk reduced by \(removed) dB")
    }

    func testFilterIsStillGoodAfterDoubleTalk() {
        let far = speechLike(seconds: 16, seed: 5)
        let echo = convolve(far, room(delayMs: 35))
        let voice = Tone.silence(seconds: 8) + speechLike(seconds: 4, seed: 99, amplitude: 0.3) + Tone.silence(seconds: 4)
        let mic = zip(echo, voice).map { $0 + $1 }
        let out = run(EchoCanceller(), mic: mic, reference: far)
        let after = (48_000 * 12)..<(48_000 * 16)
        let removed = decibels(power(mic[after]), over: power(out[after]))
        print("measured: after double talk the echo is reduced by \(removed) dB")
        XCTAssertGreaterThan(removed, 15, "after double talk the echo is reduced by \(removed) dB")
    }

    func testSilentReferenceLeavesTheMicrophoneAlone() {
        let voice = Tone.sine(500, seconds: 3, amplitude: 0.2)
        let out = run(EchoCanceller(), mic: voice, reference: Tone.silence(seconds: 3))
        XCTAssertEqual(out, Array(voice.prefix(out.count)))
    }

    func testUnrelatedReferenceDoesNotEatTheVoice() {
        // Headphones: the call is in the reference but never reaches the mic.
        let far = speechLike(seconds: 8, seed: 6)
        let voice = speechLike(seconds: 8, seed: 60, amplitude: 0.2)
        let out = run(EchoCanceller(), mic: voice, reference: far)
        let change = decibels(power(last(4, of: out)), over: power(last(4, of: voice)))
        print("measured: voice level changed by \(change) dB with headphones on")
        XCTAssertEqual(change, 0, accuracy: 0.5, "voice level changed by \(change) dB with headphones on")
    }

    func testNeverLouderThanTheMicrophone() {
        // A filter trained on one room, then the room changes completely.
        let far = speechLike(seconds: 12, seed: 8)
        let first = convolve(Array(far.prefix(48_000 * 6)), room(delayMs: 30, seed: 1))
        let second = convolve(Array(far.suffix(48_000 * 6)), room(delayMs: 90, gain: -0.5, seed: 2))
        let mic = first + second
        let out = run(EchoCanceller(), mic: mic, reference: far)
        var i = 0
        while i + block <= out.count {
            let a = power(out[i..<i + block])
            let b = power(mic[i..<i + block])
            XCTAssertLessThanOrEqual(a, b * 1.21 + 1e-12, "block at \(i) came out louder")
            i += block
        }
        let removed = decibels(power(last(2, of: mic)), over: power(last(2, of: out)))
        print("measured: after the room changed the echo is reduced by \(removed) dB")
        XCTAssertGreaterThan(removed, 12, "after the room changed the echo is reduced by \(removed) dB")
    }

    func testResetForgetsTheRoom() {
        var noise = Noise(state: 9)
        let far = noise.samples(48_000 * 3, amplitude: 0.2)
        let mic = convolve(far, room(delayMs: 35))
        let canceller = EchoCanceller()
        _ = run(canceller, mic: mic, reference: far)
        XCTAssertGreaterThan(canceller.reduction, 10)
        canceller.reset()
        XCTAssertEqual(canceller.reduction, 0)
        let quiet = canceller.process(mic: Array(mic[0..<block]), reference: [Float](repeating: 0, count: block))
        XCTAssertEqual(quiet, Array(mic[0..<block]))
    }
}
