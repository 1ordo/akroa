#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-Akroa
"""Plays generated sound into the emulator's microphone. Nothing comes from a real one.

It uses the emulator's own gRPC call `injectAudio`. Needs: pip install grpcio grpcio-tools.

    inject_tone.py --pattern tone:20 --hold tone --until-file /tmp/stop
    inject_tone.py --pattern tone:10,quiet:310,tone:10 --hold quiet --until-file /tmp/stop

Pattern parts: tone:SECONDS[@HZ], quiet:SECONDS (a room with nobody talking, about -75 dB),
zero:SECONDS (a microphone that gives nothing at all). After the pattern the --hold sound
keeps playing until the --until-file appears.

THREE RULES, because of how this emulator build behaves (37.1.11, macOS):
 1. Start the recording first. Injecting while no app has the microphone open crashes it.
 2. Stop the recording before this script ends. When an injected stream ends while an app
    is still recording, the emulator opens the computer's REAL microphone.
 3. One injection per emulator boot. After it, restart the emulator before recording again.
The shell helpers in lib.sh enforce all three and watch the real microphone the whole time.
"""
import argparse, array, math, os, random, sys, tempfile, time

def stubs(sdk):
    proto_dir = os.path.join(sdk, "emulator", "lib")
    out = os.path.join(tempfile.gettempdir(), "akroa_emu_stubs")
    os.makedirs(out, exist_ok=True)
    if not os.path.exists(os.path.join(out, "emulator_controller_pb2_grpc.py")):
        from grpc_tools import protoc
        import grpc_tools
        inc = os.path.join(os.path.dirname(grpc_tools.__file__), "_proto")
        rc = protoc.main(["protoc", f"-I{proto_dir}", f"-I{inc}", f"--python_out={out}", f"--grpc_python_out={out}",
                          os.path.join(proto_dir, "emulator_controller.proto")])
        if rc != 0:
            sys.exit("could not compile emulator_controller.proto")
    sys.path.insert(0, out)
    import emulator_controller_pb2 as pb, emulator_controller_pb2_grpc as rpc
    return pb, rpc

def parse(pattern):
    parts = []
    for item in filter(None, pattern.split(",")):
        kind, _, rest = item.partition(":")
        secs, _, hz = rest.partition("@")
        if kind not in ("tone", "quiet", "zero"):
            sys.exit(f"unknown pattern part: {item}")
        parts.append((kind, float(secs), float(hz or 440)))
    return parts

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sdk", default=os.environ.get("ANDROID_SDK_ROOT") or os.environ.get("ANDROID_HOME"))
    ap.add_argument("--grpc", default="localhost:8554")
    ap.add_argument("--pattern", default="tone:10")
    ap.add_argument("--hold", choices=["tone", "quiet", "zero"], default="tone")
    ap.add_argument("--until-file", required=True, help="keep the --hold sound going until this file exists")
    ap.add_argument("--max", type=float, default=1800, help="give up after this many seconds")
    ap.add_argument("--level", type=float, default=-12, help="tone level, dB relative to full scale")
    ap.add_argument("--rate", type=int, default=48000)
    a = ap.parse_args()
    if not a.sdk:
        sys.exit("set ANDROID_SDK_ROOT or pass --sdk")
    import grpc
    pb, rpc = stubs(a.sdk)
    amp = 32767 * (10 ** (a.level / 20))
    chunk = a.rate // 50  # 20 ms
    fmt = pb.AudioFormat(samplingRate=a.rate, channels=pb.AudioFormat.Mono, format=pb.AudioFormat.AUD_FMT_S16)
    rnd = random.Random(1)
    zeros = array.array("h", [0] * chunk).tobytes()

    def block(kind, hz, n):
        if kind == "zero":
            return zeros
        if kind == "quiet":
            return array.array("h", [rnd.randint(-10, 10) for _ in range(chunk)]).tobytes()
        w = 2 * math.pi * hz / a.rate
        return array.array("h", [int(amp * math.sin(w * (n + i))) for i in range(chunk)]).tobytes()

    def packets():
        n = 0
        start = time.monotonic()
        def send(kind, hz):
            nonlocal n
            data = block(kind, hz, n)
            n += chunk
            # Stay just ahead of real time; the emulator's buffer holds about 300 ms.
            ahead = n / a.rate - (time.monotonic() - start)
            if ahead > 0.1:
                time.sleep(ahead - 0.1)
            return pb.AudioPacket(format=fmt, timestamp=int(time.time() * 1e6), audio=data)
        for kind, secs, hz in parse(a.pattern):
            for _ in range(int(secs * a.rate) // chunk):
                yield send(kind, hz)
        print("pattern done, holding", a.hold, flush=True)
        while not os.path.exists(a.until_file) and time.monotonic() - start < a.max:
            yield send(a.hold, 440)

    with grpc.insecure_channel(a.grpc) as ch:
        call = rpc.EmulatorControllerStub(ch).injectAudio.future(packets())
        # Once the app stops recording, the emulator stops taking sound and the stream stalls,
        # so the stop file is watched from here and the call is cancelled, not finished.
        start = time.monotonic()
        while not call.done() and not os.path.exists(a.until_file) and time.monotonic() - start < a.max + 5:
            time.sleep(0.1)
        if call.done() and not call.cancelled() and call.exception() is not None:
            sys.exit(f"injection failed: {call.exception().details()}")
        call.cancel()
    print("injection ended", flush=True)

if __name__ == "__main__":
    main()
