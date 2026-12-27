#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-Akroa
"""Checks what is inside a recording pulled from the emulator.

Decodes the AAC with macOS's own `afconvert`, then reports the length, the
loudness, and how much of the sound sits at the expected tone.

    analyze.py recording.aac --freq 440
"""
import argparse, math, os, struct, subprocess, sys, tempfile, wave

def goertzel(samples, rate, freq):
    w = 2 * math.pi * freq / rate
    c = 2 * math.cos(w)
    s1 = s2 = 0.0
    for x in samples:
        s0 = x + c * s1 - s2
        s2, s1 = s1, s0
    return (s1 * s1 + s2 * s2 - c * s1 * s2) / max(len(samples), 1) ** 2 * 4

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("file")
    ap.add_argument("--freq", type=float, default=440)
    ap.add_argument("--min-seconds", type=float, default=0)
    a = ap.parse_args()
    wav = os.path.join(tempfile.mkdtemp(), "out.wav")
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16", a.file, wav], check=True)
    with wave.open(wav) as w:
        rate, n, ch = w.getframerate(), w.getnframes(), w.getnchannels()
        raw = w.readframes(n)
    samples = [s / 32768 for s in struct.unpack("<%dh" % (len(raw) // 2), raw)][::ch]
    seconds = len(samples) / rate
    rms = math.sqrt(sum(x * x for x in samples) / max(len(samples), 1))
    # Look at one second from the middle, where the tone is certainly present.
    mid = samples[len(samples) // 2 - rate // 2: len(samples) // 2 + rate // 2] or samples
    power = sum(x * x for x in mid) / max(len(mid), 1)
    tone = goertzel(mid, rate, a.freq) / 2
    share = tone / power if power > 0 else 0
    db = 20 * math.log10(rms) if rms > 0 else -120
    print(f"seconds={seconds:.2f} rate={rate} channels={ch} rms_dbfs={db:.1f} tone_{int(a.freq)}hz_share={share:.2f}")
    import shutil
    shutil.rmtree(os.path.dirname(wav), ignore_errors=True)
    sys.exit(0 if share > 0.8 and seconds >= a.min_seconds else 2)

if __name__ == "__main__":
    main()
