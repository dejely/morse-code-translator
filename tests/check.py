"""Exercise the 32-bit executable with deterministic text and audio fixtures."""
import array
import math
import os
from pathlib import Path
import random
import subprocess
import tempfile
import wave

ROOT = Path(__file__).resolve().parent.parent
PROGRAM = ROOT / "translate"
MESSAGE = "THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG 0123456789"
SOS = "... --- ... / .---- ..--- ...--"


# Validate exit status and the relevant stream so errors cannot look like valid translations.
def command(*args, expected=None, error=None, stdin=None, env=None):
    run = subprocess.run(
        [PROGRAM, *args], text=True, input=stdin, capture_output=True,
        env=env, timeout=15,
    )
    if error:
        assert run.returncode and not run.stdout and error in run.stderr, run
    else:
        assert run.returncode == 0 and run.stdout == expected + "\n", run
    return run.stdout.strip()


# Keep generated WAVs and the simulated capture helper outside the checkout.
# The microphone cases substitute a PCM pipe for arecord and use the same C/NASM path.
with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    command(ROOT / "sample.wav", expected="SOS 123")
    command("encode", stdin=" sos \t123\n", expected=SOS)
    command("decode-text", stdin=SOS, expected="SOS 123")
    command("encode", "A!", error="only A-Z")
    command("decode-text", "... /", error="invalid written Morse")
    command("decode-text", "......", error="invalid written Morse")
    command("decode-text", "//", error="invalid written Morse")

    source = work / "message.txt"
    source.write_text(MESSAGE.lower() + "\n")
    encoded = subprocess.check_output([PROGRAM, "encode", "--file", source], text=True)
    source.write_text(encoded)
    command("decode-text", "--file", source, expected=MESSAGE)

    rng = random.Random(246)
    live_pcm = bytearray(b"\0" * 16000)
    for speed in (5, 20, 30):
        path = work / "clean.wav"
        command("encode", "--wpm", str(speed), "--wav", path, MESSAGE, expected=encoded.strip())
        command("decode-wav", path, expected=MESSAGE)

        with wave.open(str(path), "rb") as clean:
            raw = clean.readframes(clean.getnframes())

        # Inject reproducible broadband noise into the right channel.
        stereo = array.array("h")
        for sample in array.array("h", raw):
            stereo.extend((0, sample + rng.randint(-2000, 2000)))
        path = work / "noisy.wav"
        with wave.open(str(path), "wb") as noisy:
            noisy.setparams((2, 2, 8000, 0, "NONE", ""))
            noisy.writeframes(stereo.tobytes())
        command(path, expected=MESSAGE)

    path = work / "single.wav"
    command("encode", "--wav", path, "T", expected="-")
    command(path, error="ambiguous timing")
    command("--wpm", "20", path, expected="T")
    path.write_bytes(path.read_bytes()[:-1])
    command(path, error="truncated")

    # Feed two messages at different speeds through the arecord raw PCM pipe.
    for speed in (12, 27):
        path = work / "live.wav"
        command("encode", "--wpm", str(speed), "--wav", path, "SOS 123", expected=SOS)
        with wave.open(str(path), "rb") as audio:
            live_pcm += audio.readframes(audio.getnframes()) + b"\0" * (16000 * 3)
    capture = work / "capture.pcm"
    capture.write_bytes(live_pcm)
    stub = work / "arecord"
    stub.write_text('#!/bin/sh\ncat "$MORSE_TEST_PCM"\n')
    stub.chmod(0o755)
    env = dict(os.environ, PATH=f"{work}:{os.environ['PATH']}", MORSE_TEST_PCM=str(capture))
    command("listen", expected="SOS 123\nSOS 123", env=env)

    # A weak signal under louder, continuous low-frequency room noise.
    noisy_live = array.array("h")
    for frame, sample in enumerate(array.array("h", live_pcm)):
        hum = 5500 * math.sin(math.tau * 120 * frame / 8000)
        noisy_live.append(round(sample * 0.16 + hum + rng.randint(-400, 400)))
    capture.write_bytes(noisy_live.tobytes())
    command("listen", expected="SOS 123\nSOS 123", env=env)

    # Verify an alternate pitch against the same capture interface.
    alternate = array.array("h", [0] * 8000)
    for units in (1, -1, 1, -1, 1):  # S at 20 WPM
        alternate.extend(
            round(4000 * math.sin(math.tau * 880 * frame / 8000)) if units > 0 else 0
            for frame in range(480)
        )
    alternate.extend([0] * 24000)
    capture.write_bytes(alternate.tobytes())
    command("listen", "--tone-hz", "880", expected="S", env=env)
    command("listen", "--tone-hz", "250", error="300 to 2000", env=env)

print("Morse CLI checks passed")
