// SPDX-License-Identifier: LicenseRef-Akroa
import Accelerate
import Foundation

/// Samples placed by timestamp on one shared timeline, where position 0 is the
/// moment the session started. A source that delivers nothing for a while (a
/// tap with no sound playing, a microphone being swapped) leaves a gap, and a
/// gap reads back as silence, so the two tracks stay lined up.
public struct SampleTimeline {
    /// A chunk landing later than this after the previous one is a real gap.
    public static let gapTolerance = AudioSpec.samples(0.1)
    /// A chunk landing earlier than this before the previous one's end overlaps it.
    public static let overlapTolerance = AudioSpec.samples(0.2)

    /// Position of `storage[0]`. Everything before it has been read.
    public private(set) var base: Int64 = 0
    private var storage: [Float] = []
    /// Where the next chunk lands if it follows on directly.
    public private(set) var next: Int64?
    /// Position of the first sample this source ever delivered.
    public private(set) var firstPosition: Int64?

    public init() {}

    public var end: Int64 { base + Int64(storage.count) }

    /// Places a chunk whose first sample belongs at `target`.
    public mutating func place(_ samples: [Float], at target: Int64) {
        guard !samples.isEmpty else { return }
        var chunk = samples[...]
        var position = next ?? target
        let delta = target - position
        if delta > SampleTimeline.gapTolerance {
            position = target
        } else if delta < -SampleTimeline.overlapTolerance {
            // The source ran ahead of the clock: drop the overlap to realign.
            chunk = chunk.dropFirst(Int(min(Int64(chunk.count), -delta)))
            guard !chunk.isEmpty else { return }
        }
        if position < base {
            let skip = Int(min(Int64(chunk.count), base - position))
            chunk = chunk.dropFirst(skip)
            position += Int64(skip)
            guard !chunk.isEmpty else {
                next = position
                return
            }
        }
        if firstPosition == nil { firstPosition = position }
        let offset = Int(position - base)
        if offset > storage.count {
            storage.append(contentsOf: [Float](repeating: 0, count: offset - storage.count))
        }
        let overwrite = min(storage.count - offset, chunk.count)
        if overwrite > 0 {
            storage.replaceSubrange(offset..<offset + overwrite, with: chunk.prefix(overwrite))
        }
        storage.append(contentsOf: chunk.dropFirst(overwrite))
        next = position + Int64(chunk.count)
    }

    /// Reads `count` samples from `position`, silence where nothing arrived,
    /// and forgets everything up to the end of what was read.
    public mutating func read(from position: Int64, count: Int) -> [Float] {
        let out = peek(from: position, count: count)
        discard(before: position + Int64(count))
        return out
    }

    /// The same samples as `read`, kept for a later read.
    public func peek(from position: Int64, count: Int) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        let start = max(position, base)
        let stop = min(position + Int64(count), end)
        if stop > start {
            let from = Int(start - base)
            let into = Int(start - position)
            let n = Int(stop - start)
            out.replaceSubrange(into..<into + n, with: storage[from..<from + n])
        }
        return out
    }

    public mutating func discard(before position: Int64) {
        guard position > base else { return }
        let drop = Int(min(Int64(storage.count), position - base))
        storage.removeFirst(drop)
        base = position
    }
}

public enum Level {
    /// Root mean square of a block, 0 for an empty one.
    public static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var value: Float = 0
        vDSP_rmsqv(samples, 1, &value, vDSP_Length(samples.count))
        return value
    }

    public static func decibels(_ rms: Float) -> Float {
        rms <= 0 ? -120 : max(-120, 20 * log10(rms))
    }

    /// Louder than this on the microphone counts as sound. A quiet room sits
    /// around -60 dBFS on a laptop microphone, speech well above -40.
    public static let micThreshold: Float = pow(10, -45 / 20)
    /// App sound is digital, so its silence is close to exact.
    public static let appThreshold: Float = pow(10, -60 / 20)
}

/// Decides where one recording ends and the next begins in a long session:
/// after a stretch of silence on both tracks, the recording is closed a little
/// after the last sound, and the next sound opens a new one linked to it.
public struct SilenceSplitter: Equatable, Sendable {
    public struct Config: Equatable, Sendable {
        /// Silence on both tracks that ends a recording.
        public var silence: Int64 = AudioSpec.samples(300)
        /// Silence kept after the last sound.
        public var tail: Int64 = AudioSpec.samples(5)
        /// Sound kept from before the block that woke the recorder, so the
        /// first syllable is not cut.
        public var preroll: Int64 = AudioSpec.samples(1)

        public init() {}
    }

    public enum Event: Equatable, Sendable {
        case none
        /// Close the current recording so that it ends at this position.
        case closePart(end: Int64)
        /// Open a new recording that starts at this position.
        case openPart(start: Int64)
    }

    public let config: Config
    public private(set) var isOpen = true
    /// Where the last sound ended, or where the recording started.
    public private(set) var lastSound: Int64
    public private(set) var closedAt: Int64 = 0

    public init(config: Config = Config(), start: Int64 = 0) {
        self.config = config
        self.lastSound = start
    }

    /// Feed every block in order. `loud` is true when either track has sound.
    public mutating func feed(position: Int64, length: Int64, loud: Bool) -> Event {
        let end = position + length
        if isOpen {
            if loud {
                lastSound = end
                return .none
            }
            guard end - lastSound >= config.silence else { return .none }
            isOpen = false
            closedAt = min(lastSound + config.tail, end)
            return .closePart(end: closedAt)
        }
        guard loud else { return .none }
        isOpen = true
        lastSound = end
        return .openPart(start: max(closedAt, position - config.preroll))
    }

    /// Starts counting afresh from `position`, with a recording open.
    public mutating func reset(at position: Int64) {
        isOpen = true
        lastSound = position
        closedAt = position
    }
}
