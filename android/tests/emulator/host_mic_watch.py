#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-Akroa
"""macOS only. Watches whether the emulator takes the computer's real microphone.

Ten times a second it asks CoreAudio which programs are recording. It never opens the
microphone itself. If the emulator is one of them, it force-stops the app on the emulator
at once, so nothing from the room is written, and leaves a trip file. Other programs, such
as a video call the person is in, are left alone and only named.

    host_mic_watch.py ADB SERIAL APP_ID TRIP_FILE        runs until killed
    host_mic_watch.py --once                             prints the state and exits
"""
import ctypes, ctypes.util, struct, subprocess, sys, time

ca = ctypes.CDLL(ctypes.util.find_library("CoreAudio"))

class Addr(ctypes.Structure):
    _fields_ = [("sel", ctypes.c_uint32), ("scope", ctypes.c_uint32), ("elem", ctypes.c_uint32)]

def four(s):
    return struct.unpack(">I", s.encode())[0]

def words(obj, sel):
    a = Addr(four(sel), four("glob"), 0)
    size = ctypes.c_uint32(0)
    if ca.AudioObjectGetPropertyDataSize(ctypes.c_uint32(obj), ctypes.byref(a), 0, None, ctypes.byref(size)):
        return []
    buf = (ctypes.c_uint32 * max(1, size.value // 4))()
    if ca.AudioObjectGetPropertyData(ctypes.c_uint32(obj), ctypes.byref(a), 0, None, ctypes.byref(size), buf):
        return []
    return list(buf)[: size.value // 4]

def in_use():
    dev = words(1, "dIn ")
    return bool(dev and (words(dev[0], "gone") or [0])[0])

def recorders():
    """Names of the programs that are recording right now, or None if macOS cannot say."""
    procs = words(1, "prs#")
    if not procs:
        return None
    names = []
    for p in procs:
        if (words(p, "piri") or [0])[0]:
            pid = (words(p, "ppid") or [0])[0]
            name = subprocess.run(["ps", "-o", "comm=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
            names.append(f"pid {pid} {name.rsplit('/', 1)[-1]}")
    return names

def emulator_recording():
    """(is the emulator recording, who is recording). Older macOS cannot name programs, and
    there any use of the microphone counts as the emulator's."""
    names = recorders()
    if names is None:
        return in_use(), ["unknown program"] if in_use() else []
    return any("qemu-system" in n or "emulator" in n for n in names), names

def main():
    if sys.argv[1:] == ["--once"]:
        emu, names = emulator_recording()
        print(f"emulator={int(emu)} others={', '.join(n for n in names if 'qemu-system' not in n) or 'none'}")
        return
    adb, serial, app, trip = sys.argv[1:5]
    while True:
        emu, names = emulator_recording()
        if emu:
            subprocess.run([adb, "-s", serial, "shell", "am", "force-stop", app])
            with open(trip, "w") as f:
                f.write(f"{time.strftime('%H:%M:%S')} the emulator opened the computer's microphone ({', '.join(names)})\n")
            print("STOPPED: the emulator opened the computer's microphone", file=sys.stderr, flush=True)
            return
        time.sleep(0.1)

if __name__ == "__main__":
    main()
