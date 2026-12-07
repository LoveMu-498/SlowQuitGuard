#!/usr/bin/env python3
"""Generate the PCM WAV files bundled with SlowQuitGuard."""
from pathlib import Path
import math
import struct
import wave

RATE = 44100
HOLD_RATE = 22050
ROOT = Path(__file__).resolve().parent.parent


def write_wave(name, sample_rate, samples):
    folder = ROOT / "Resources/Sounds"
    folder.mkdir(parents=True, exist_ok=True)
    with wave.open(str(folder / f"{name}.wav"), "wb") as stream:
        stream.setnchannels(1)
        stream.setsampwidth(2)
        stream.setframerate(sample_rate)
        stream.writeframes(struct.pack(f"<{len(samples)}h", *samples))


def cue(name, duration, notes):
    samples = []
    for index in range(round(duration * RATE)):
        time = index / RATE
        value = 0.0
        for start, length, frequency, gain in notes:
            local = time - start
            if 0 <= local < length:
                attack = min(1, local / 0.018)
                release = min(1, (length - local) / 0.045)
                envelope = math.sin(attack * math.pi / 2) ** 2 * math.sin(release * math.pi / 2) ** 2
                value += gain * envelope * math.sin(2 * math.pi * frequency * local)
        assert abs(value) < 0.95
        samples.append(round(value * 32767))
    write_wave(name, RATE, samples)


def duration_cue(name, duration, start_frequency, end_frequency, attack, harmonic):
    samples = []
    for index in range(round(duration * HOLD_RATE)):
        time = index / HOLD_RATE
        phase = 2 * math.pi * (
            start_frequency * time + (end_frequency - start_frequency) * time * time / (2 * duration)
        )
        onset = math.sin(min(1, time / attack) * math.pi / 2)
        release = math.sin(min(1, (duration - time) / 0.045) * math.pi / 2)
        value = 0.5 * (math.sin(phase) + harmonic * math.sin(2 * phase))
        samples.append(round(value * onset * onset * release * release * 32767))
    write_wave(name, HOLD_RATE, samples)


def encouragement_cue(tenths):
    duration = tenths / 10
    samples = []
    phases = [0.0] * 4
    for index in range(round(duration * HOLD_RATE)):
        time = index / HOLD_RATE
        mixed = 0.0
        # Octave-spaced voices rise together and cycle at zero gain.
        for voice, phase in enumerate(phases):
            octave = (time / 1.5 + voice) % 4
            frequency = 110 * 2 ** octave
            envelope = math.sin(math.pi * octave / 4)
            mixed += (envelope * envelope) * math.sin(phase)
            phases[voice] = (phase + 2 * math.pi * frequency / HOLD_RATE) % (2 * math.pi)
        attack = math.sin(min(1, time / 0.035) * math.pi / 2)
        release = math.sin(min(1, (duration - time) / 0.06) * math.pi / 2)
        gain = 0.12 + 0.24 * time / duration
        samples.append(round(mixed / 2 * gain * attack * attack * release * release * 32767))
    write_wave(f"encouragement-{tenths}", HOLD_RATE, samples)


if __name__ == "__main__":
    cue("softRise", 0.18, [(0, 0.11, 440, 0.34), (0.065, 0.115, 554.37, 0.30)])
    cue("softTap", 0.10, [(0, 0.10, 260, 0.42)])
    cue("lowDouble", 0.28, [(0, 0.105, 392, 0.44), (0.15, 0.13, 330, 0.44)])
    duration_cue("durationShorter", 0.12, 940, 620, attack=0.006, harmonic=0.23)
    duration_cue("durationLonger", 0.20, 440, 690, attack=0.026, harmonic=0.08)
    for tenths in range(5, 31):
        encouragement_cue(tenths)
