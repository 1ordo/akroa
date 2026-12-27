// SPDX-License-Identifier: LicenseRef-Akroa
import AVFoundation

// Plays one sine tone through the default output, then quits.
// Usage: tone-player <frequency in Hz> <seconds> [amplitude 0 to 1]
// Used by scripts/sound-check.sh, wrapped in two app bundles with different
// bundle ids, to show that only the allowed app reaches the app track.

let arguments = CommandLine.arguments
let frequency = arguments.count > 1 ? Double(arguments[1]) ?? 880 : 880
let seconds = arguments.count > 2 ? Double(arguments[2]) ?? 5 : 5
let amplitude = Float(min(0.5, arguments.count > 3 ? Double(arguments[3]) ?? 0.1 : 0.1))

let engine = AVAudioEngine()
let rate = engine.outputNode.inputFormat(forBus: 0).sampleRate
guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else {
    FileHandle.standardError.write(Data("No output device.\n".utf8))
    exit(1)
}

var phase = 0.0
var played = 0.0
let total = seconds * rate
let ramp = 0.05 * rate // fade in and out, so there is no click

let source = AVAudioSourceNode { _, _, frameCount, bufferList -> OSStatus in
    let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
    for frame in 0..<Int(frameCount) {
        let fade = Float(max(0, min(1, min(played / ramp, (total - played) / ramp))))
        let value = Float(sin(phase)) * amplitude * fade
        phase += 2 * Double.pi * frequency / rate
        if phase > 2 * Double.pi { phase -= 2 * Double.pi }
        played += 1
        for buffer in buffers {
            buffer.mData?.assumingMemoryBound(to: Float.self)[frame] = value
        }
    }
    return noErr
}

engine.attach(source)
engine.connect(source, to: engine.mainMixerNode, format: format)
do {
    try engine.start()
} catch {
    FileHandle.standardError.write(Data("Could not start playback: \(error.localizedDescription)\n".utf8))
    exit(1)
}
Thread.sleep(forTimeInterval: seconds + 0.2)
engine.stop()
