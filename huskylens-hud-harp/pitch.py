"""Length → pitch mapping. Longer strings sound lower. Pure functions only."""

from __future__ import annotations

import math
from typing import Iterable

# MIDI note numbers for scale building (C4 = 60).
_NOTE_NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

# Relative semitone steps within one octave for each scale family.
SCALE_STEPS = {
    "pentatonic": (0, 2, 4, 7, 9),          # C major pentatonic
    "major": (0, 2, 4, 5, 7, 9, 11),        # C major
    "chromatic": tuple(range(12)),
}

SCALE_CYCLE = ("pentatonic", "major", "chromatic")

# Roughly three octaves starting at C3.
DEFAULT_ROOT_MIDI = 48  # C3
DEFAULT_OCTAVES = 3


def midi_to_freq(midi: float) -> float:
    return 440.0 * (2.0 ** ((midi - 69.0) / 12.0))


def midi_to_name(midi: int) -> str:
    name = _NOTE_NAMES[midi % 12]
    octave = midi // 12 - 1
    return f"{name}{octave}"


def scale_midis(
    scale_name: str = "pentatonic",
    root_midi: int = DEFAULT_ROOT_MIDI,
    octaves: int = DEFAULT_OCTAVES,
) -> list[int]:
    steps = SCALE_STEPS[scale_name]
    notes: list[int] = []
    for octv in range(octaves):
        base = root_midi + 12 * octv
        for step in steps:
            notes.append(base + step)
    # Include the top tonic so the range closes cleanly.
    top = root_midi + 12 * octaves
    if notes[-1] != top:
        notes.append(top)
    return notes


def next_scale(scale_name: str) -> str:
    try:
        idx = SCALE_CYCLE.index(scale_name)
    except ValueError:
        return SCALE_CYCLE[0]
    return SCALE_CYCLE[(idx + 1) % len(SCALE_CYCLE)]


def length_to_midi(
    length_px: float,
    *,
    min_len: float = 80.0,
    max_len: float,
    scale_name: str = "pentatonic",
    root_midi: int = DEFAULT_ROOT_MIDI,
    octaves: int = DEFAULT_OCTAVES,
) -> int:
    """Map pixel length onto a quantized scale. Longer → lower."""
    notes = scale_midis(scale_name, root_midi=root_midi, octaves=octaves)
    if max_len <= min_len:
        return notes[0]
    t = (length_px - min_len) / (max_len - min_len)
    t = 0.0 if t < 0.0 else 1.0 if t > 1.0 else t
    # Invert: short → high index (higher pitch), long → low index.
    idx = int(round((1.0 - t) * (len(notes) - 1)))
    return notes[idx]


def length_to_note(
    length_px: float,
    *,
    min_len: float = 80.0,
    max_len: float,
    scale_name: str = "pentatonic",
    root_midi: int = DEFAULT_ROOT_MIDI,
    octaves: int = DEFAULT_OCTAVES,
) -> tuple[float, str, int]:
    """Return (frequency_hz, note_name, midi)."""
    midi = length_to_midi(
        length_px,
        min_len=min_len,
        max_len=max_len,
        scale_name=scale_name,
        root_midi=root_midi,
        octaves=octaves,
    )
    return midi_to_freq(midi), midi_to_name(midi), midi


def screen_diagonal(width: float, height: float) -> float:
    return math.hypot(width, height)


def all_scale_frequencies(scale_names: Iterable[str] | None = None) -> list[float]:
    names = list(scale_names) if scale_names is not None else list(SCALE_CYCLE)
    freqs: list[float] = []
    for name in names:
        for midi in scale_midis(name):
            freqs.append(midi_to_freq(midi))
    # Unique, stable order.
    seen: set[float] = set()
    out: list[float] = []
    for f in freqs:
        key = round(f, 3)
        if key not in seen:
            seen.add(key)
            out.append(f)
    return out
