// SPDX-License-Identifier: LicenseRef-Akroa
import Accelerate
import Foundation

/// Removes the call's sound from the microphone, so a call played through the
/// speakers is not recorded twice.
///
/// It works on the recorded samples only. The app track is the reference: an
/// adaptive filter learns how that sound arrives at the microphone (delay and
/// room) and subtracts its estimate. Nothing here touches playback, the output
/// device or its volume, so it cannot turn down a call or music. That is why
/// this does not use macOS voice processing, which lowers other audio.
///
/// The filter is a partitioned block frequency-domain adaptive filter kept in
/// two copies. The background copy adapts all the time. The foreground copy
/// makes the output and only takes the background's weights when those are
/// clearly better. When you talk over the far end the background copy is
/// thrown off, is not adopted, and your voice passes through.
///
/// Keeping two echo path models is a standard technique (Ochiai, Araseki and
/// Ogihara, 1977). The idea of cancelling in software with the app sound as
/// the reference follows humla's echo pass (MIT). The filter itself is
/// written for this project.
public final class EchoCanceller {
    public static let isImplemented = true

    /// How far ahead of the microphone the caller should read the reference,
    /// so an echo stamped slightly before its reference can still be modelled.
    public static let lookahead = 2 * AudioSpec.blockSize

    /// A block of floats that stays put, so vDSP can work in place.
    private final class Plane {
        let p: UnsafeMutablePointer<Float>
        let count: Int

        init(_ count: Int) {
            self.count = count
            p = .allocate(capacity: count)
            p.initialize(repeating: 0, count: count)
        }

        deinit { p.deallocate() }

        func clear() { vDSP_vclr(p, 1, vDSP_Length(count)) }
        func copy(from other: Plane) { p.update(from: other.p, count: count) }
    }

    private let n = AudioSpec.blockSize
    private let size = 2 * AudioSpec.blockSize
    /// 24 blocks of 512 samples at 48 kHz: 256 ms of delay and room.
    private let partitions: Int
    /// Step per partition. A filter of P partitions is stable below 2 / P.
    private let step: Float

    private let forward: vDSP_DFT_Setup
    private let inverse: vDSP_DFT_Setup

    /// The last two reference blocks.
    private let frame: Plane
    private let zeros: Plane
    /// Reference spectra, one per partition, newest at `head`.
    private let xRe: Plane
    private let xIm: Plane
    private var head = 0
    private let power: Plane

    private let backRe: Plane
    private let backIm: Plane
    private let foreRe: Plane
    private let foreIm: Plane

    private let accRe: Plane
    private let accIm: Plane
    private let outRe: Plane
    private let outIm: Plane
    /// Spectra of what the background and the foreground filter leave over.
    private let eRe: Plane
    private let eIm: Plane
    private let fRe: Plane
    private let fIm: Plane
    private let gRe: Plane
    private let gIm: Plane
    /// Smoothed power of the background filter's leftover, per bin.
    private let errorPower: Plane
    /// Smoothed power of the echo the foreground filter expects, per bin.
    private let echoPower: Plane
    private let expected: Plane
    private let scale: Plane
    private let echo: Plane
    private let backError: Plane
    private let foreError: Plane

    private var micEnergy: Float = 0
    private var foreEnergy: Float = 0
    /// Energy the background filter saves over the foreground one, averaged
    /// over about 3 and about 10 blocks, with the chance swing of each.
    private var fastSaved: Float = 0
    private var fastSwing: Float = 0
    private var slowSaved: Float = 0
    private var slowSwing: Float = 0
    private var hasForeground = false
    /// Set once the foreground filter has removed 10 dB. Only then is its
    /// idea of how much echo to expect good enough to tell echo from voice.
    private var proven = false

    /// Decibels of echo being removed right now, smoothed. For tests and logs.
    public private(set) var reduction: Float = 0

    public init(partitions: Int = 24) {
        self.partitions = partitions
        step = 1 / Float(partitions)
        forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(2 * AudioSpec.blockSize), .FORWARD)!
        inverse = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(2 * AudioSpec.blockSize), .INVERSE)!
        let size = 2 * AudioSpec.blockSize
        frame = Plane(size)
        zeros = Plane(size)
        xRe = Plane(partitions * size)
        xIm = Plane(partitions * size)
        power = Plane(size)
        backRe = Plane(partitions * size)
        backIm = Plane(partitions * size)
        foreRe = Plane(partitions * size)
        foreIm = Plane(partitions * size)
        accRe = Plane(size)
        accIm = Plane(size)
        outRe = Plane(size)
        outIm = Plane(size)
        eRe = Plane(size)
        eIm = Plane(size)
        fRe = Plane(size)
        fIm = Plane(size)
        gRe = Plane(size)
        gIm = Plane(size)
        errorPower = Plane(size)
        echoPower = Plane(size)
        expected = Plane(size)
        scale = Plane(size)
        echo = Plane(AudioSpec.blockSize)
        backError = Plane(AudioSpec.blockSize)
        foreError = Plane(AudioSpec.blockSize)
    }

    deinit {
        vDSP_DFT_DestroySetup(forward)
        vDSP_DFT_DestroySetup(inverse)
    }

    public func reset() {
        for plane in [frame, xRe, xIm, power, errorPower, echoPower, backRe, backIm, foreRe, foreIm] { plane.clear() }
        micEnergy = 0
        foreEnergy = 0
        clearJudgement()
        hasForeground = false
        proven = false
        reduction = 0
        head = 0
    }

    private func clearJudgement() {
        fastSaved = 0
        fastSwing = 0
        slowSaved = 0
        slowSwing = 0
    }

    /// One block of microphone with the reference that belongs to it. Both
    /// must be `AudioSpec.blockSize` long. Returns the cleaned microphone.
    public func process(mic: [Float], reference: [Float]) -> [Float] {
        guard mic.count == n, reference.count == n else { return mic }
        let bins = vDSP_Length(size)
        let half = vDSP_Length(n)

        // 1. Spectrum of the last two reference blocks goes on the history.
        head = (head + partitions - 1) % partitions
        frame.p.update(from: frame.p + n, count: n)
        reference.withUnsafeBufferPointer { (frame.p + n).update(from: $0.baseAddress!, count: n) }
        vDSP_DFT_Execute(forward, frame.p, zeros.p, xRe.p + head * size, xIm.p + head * size)

        // 2. Smoothed reference power per bin, for the step size.
        var newest = DSPSplitComplex(realp: xRe.p + head * size, imagp: xIm.p + head * size)
        vDSP_zvmags(&newest, 1, accRe.p, 1, bins)
        var keep: Float = 0.9
        var take: Float = 0.1
        vDSP_vsmsma(power.p, 1, &keep, accRe.p, 1, &take, power.p, 1, bins)

        // 3. What each filter leaves of the microphone.
        mic.withUnsafeBufferPointer { micPointer in
            estimate(backRe, backIm)
            vDSP_vsub(echo.p, 1, micPointer.baseAddress!, 1, backError.p, 1, half)
            if hasForeground {
                estimate(foreRe, foreIm)
                vDSP_vsub(echo.p, 1, micPointer.baseAddress!, 1, foreError.p, 1, half)
                // Power of the echo the trusted filter expects, per bin. Half,
                // because the leftovers are measured over half a frame.
                var product = DSPSplitComplex(realp: accRe.p, imagp: accIm.p)
                var halfPower: Float = 0.5 * take
                vDSP_zvmags(&product, 1, scale.p, 1, bins)
                vDSP_vsmsma(echoPower.p, 1, &keep, scale.p, 1, &halfPower, echoPower.p, 1, bins)
            } else {
                foreError.p.update(from: micPointer.baseAddress!, count: n)
            }
        }

        // 4. Both leftovers as spectra, each placed in the second half of a frame.
        spectrum(of: backError, re: eRe, im: eIm)
        spectrum(of: foreError, re: fRe, im: fIm)
        var back = DSPSplitComplex(realp: eRe.p, imagp: eIm.p)
        var fore = DSPSplitComplex(realp: fRe.p, imagp: fIm.p)
        vDSP_zvmags(&back, 1, accRe.p, 1, bins)
        vDSP_vsmsma(errorPower.p, 1, &keep, accRe.p, 1, &take, errorPower.p, 1, bins)

        // 5. Decide which filter to trust, looking only where the reference
        // has energy. Total energy is a poor judge: with your voice louder
        // than the echo, removing all of the echo barely moves it. So the
        // energy the background filter saves is weighed against how far that
        // figure can swing by chance, which grows with the level of the
        // leftover and with how much the two estimates differ.
        // Summed bin power over size squared is the mean square of the signal.
        var referencePower: Float = 0
        vDSP_sve(power.p, 1, &referencePower, bins)
        let referenceActive = referencePower / Float(size * size) > 1e-8

        var d: Float = 0
        mic.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress!, 1, &d, half) }

        if referenceActive {
            var b: Float = 0
            var f: Float = 0
            var apart: Float = 0
            vDSP_dotpr(accRe.p, 1, power.p, 1, &b, bins)
            vDSP_zvmags(&fore, 1, accRe.p, 1, bins)
            vDSP_dotpr(accRe.p, 1, power.p, 1, &f, bins)
            var difference = DSPSplitComplex(realp: outRe.p, imagp: outIm.p)
            vDSP_zvsub(&back, 1, &fore, 1, &difference, 1, bins)
            vDSP_zvmags(&difference, 1, accRe.p, 1, bins)
            vDSP_dotpr(accRe.p, 1, power.p, 1, &apart, bins)

            let saved = f - b
            let swing = f * apart
            fastSaved = 0.7 * fastSaved + 0.3 * saved
            fastSwing = 0.49 * fastSwing + 0.09 * swing
            slowSaved = 0.9 * slowSaved + 0.1 * saved
            slowSwing = 0.81 * slowSwing + 0.01 * swing
            if fastSaved * abs(fastSaved) > 0.6 * fastSwing || slowSaved * abs(slowSaved) > 0.2 * slowSwing {
                // The background filter is better beyond chance: adopt it.
                foreRe.copy(from: backRe)
                foreIm.copy(from: backIm)
                hasForeground = true
                clearJudgement()
            } else if b > 2 * f, -slowSaved * abs(slowSaved) > 3 * slowSwing {
                // The background filter has gone clearly wrong, as it can when
                // someone talks over the far end for long. Start it again from
                // the trusted one. Being a little worse on one block is normal
                // and is not a reason to do this.
                backRe.copy(from: foreRe)
                backIm.copy(from: foreIm)
                clearJudgement()
            }
            adapt()
        }

        var left: Float = 0
        vDSP_svesq(foreError.p, 1, &left, half)
        if referenceActive {
            micEnergy = 0.85 * micEnergy + 0.15 * d
            foreEnergy = 0.85 * foreEnergy + 0.15 * left
            if micEnergy > 1e-9, foreEnergy > 0 {
                reduction = 0.9 * reduction + 0.1 * max(0, 10 * log10(micEnergy / foreEnergy))
                if reduction > 10 { proven = true }
            }
        }

        // Never hand back something louder than what came in.
        if left > 1.2 * d { return mic }
        return Array(UnsafeBufferPointer(start: foreError.p, count: n))
    }

    /// Writes the echo a filter predicts for the newest block into `echo`.
    private func estimate(_ wRe: Plane, _ wIm: Plane) {
        let bins = vDSP_Length(size)
        accRe.clear()
        accIm.clear()
        var acc = DSPSplitComplex(realp: accRe.p, imagp: accIm.p)
        var sum = acc
        for p in 0..<partitions {
            let index = (head + p) % partitions
            var w = DSPSplitComplex(realp: wRe.p + p * size, imagp: wIm.p + p * size)
            var x = DSPSplitComplex(realp: xRe.p + index * size, imagp: xIm.p + index * size)
            vDSP_zvma(&w, 1, &x, 1, &sum, 1, &acc, 1, bins)
        }
        vDSP_DFT_Execute(inverse, accRe.p, accIm.p, outRe.p, outIm.p)
        // The second half of the frame is the part free of wrap-around.
        var gain = 1 / Float(size)
        vDSP_vsmul(outRe.p + n, 1, &gain, echo.p, 1, vDSP_Length(n))
    }

    private func spectrum(of block: Plane, re: Plane, im: Plane) {
        vDSP_vclr(outRe.p, 1, vDSP_Length(n))
        (outRe.p + n).update(from: block.p, count: n)
        vDSP_DFT_Execute(forward, outRe.p, zeros.p, re.p, im.p)
    }

    /// One normalised step of the background filter towards a smaller error.
    private func adapt() {
        let bins = vDSP_Length(size)
        // Step per bin: the error divided by the reference power there. The
        // floor keeps bins with almost no reference from taking wild steps.
        var mean: Float = 0
        vDSP_meanv(power.p, 1, &mean, bins)
        var floor = max(mean * 0.01, 1e-6)
        vDSP_vsadd(power.p, 1, &floor, scale.p, 1, bins)

        // Once the trusted filter has proven itself it says how much echo to
        // expect in each bin. Before that a large leftover just means it has
        // not learned the room yet, and slowing down would stall it. Where the leftover is far above that, the extra is your voice
        // or the room, not echo, and the step there shrinks so the filter does
        // not chase it. Bins where the trusted filter expects next to nothing
        // get a share of the overall echo level, so a changed room can still
        // be learned there.
        var totalEcho: Float = 0
        var totalReference: Float = 0
        vDSP_sve(echoPower.p, 1, &totalEcho, bins)
        vDSP_sve(power.p, 1, &totalReference, bins)
        if proven, totalEcho > 1e-12, totalReference > 0 {
            var share = 0.1 * totalEcho / totalReference
            vDSP_vsmul(power.p, 1, &share, expected.p, 1, bins)
            vDSP_vmax(expected.p, 1, echoPower.p, 1, expected.p, 1, bins)
            var tiny: Float = 1e-12
            vDSP_vsadd(expected.p, 1, &tiny, expected.p, 1, bins)
            // scale *= 1 + leftover / expected
            vDSP_vdiv(expected.p, 1, errorPower.p, 1, expected.p, 1, bins)
            var one: Float = 1
            vDSP_vsadd(expected.p, 1, &one, expected.p, 1, bins)
            vDSP_vmul(scale.p, 1, expected.p, 1, scale.p, 1, bins)
        }
        var mu = step
        vDSP_svdiv(&mu, scale.p, 1, scale.p, 1, bins)
        vDSP_vmul(eRe.p, 1, scale.p, 1, gRe.p, 1, bins)
        vDSP_vmul(eIm.p, 1, scale.p, 1, gIm.p, 1, bins)

        var error = DSPSplitComplex(realp: gRe.p, imagp: gIm.p)
        var gain = 1 / Float(size)
        for p in 0..<partitions {
            let index = (head + p) % partitions
            var x = DSPSplitComplex(realp: xRe.p + index * size, imagp: xIm.p + index * size)
            var gradient = DSPSplitComplex(realp: accRe.p, imagp: accIm.p)
            vDSP_zvcmul(&x, 1, &error, 1, &gradient, 1, bins) // conj(X) * E
            // Keep only the first half in time, the part a filter of this
            // length can hold. Without this the filter wraps around on itself.
            vDSP_DFT_Execute(inverse, accRe.p, accIm.p, outRe.p, outIm.p)
            vDSP_vsmul(outRe.p, 1, &gain, outRe.p, 1, vDSP_Length(n))
            vDSP_vclr(outRe.p + n, 1, vDSP_Length(n))
            vDSP_DFT_Execute(forward, outRe.p, zeros.p, accRe.p, accIm.p)
            vDSP_vadd(backRe.p + p * size, 1, accRe.p, 1, backRe.p + p * size, 1, bins)
            vDSP_vadd(backIm.p + p * size, 1, accIm.p, 1, backIm.p + p * size, 1, bins)
        }
    }
}
