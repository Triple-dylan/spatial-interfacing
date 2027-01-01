"""Karplus-Strong plucked-string synth with per-note buffer cache."""

from __future__ import annotations

import numpy as np
import pygame


class PluckSynth:
    def __init__(self, sample_rate: int = 44100):
        self.sr = sample_rate
        self.cache: dict[float, pygame.mixer.Sound] = {}

    def _render(self, freq: float) -> pygame.mixer.Sound:
        key = round(freq, 1)
        if key in self.cache:
            return self.cache[key]
        n = max(2, int(self.sr / max(freq, 1.0)))
        dur = 2.2
        total = int(self.sr * dur)
        buf = np.random.uniform(-1, 1, n).astype(np.float32)
        out = np.zeros(total, dtype=np.float32)
        decay = 0.996
        for start in range(0, total, n):
            end = min(start + n, total)
            out[start:end] = buf[: end - start]
            nxt = np.empty_like(buf)
            nxt[:-1] = buf[1:]
            buf[:-1] = decay * 0.5 * (buf[:-1] + nxt[:-1])
            buf[-1] = decay * 0.5 * (buf[-1] + buf[0])
        fade = int(self.sr * 0.05)
        out[-fade:] *= np.linspace(1, 0, fade, dtype=np.float32)
        out *= 0.55
        stereo = np.column_stack([out, out])
        sound = pygame.sndarray.make_sound((stereo * 32767).astype(np.int16))
        self.cache[key] = sound
        return sound

    def precompute(self, frequencies) -> None:
        for freq in frequencies:
            self._render(freq)

    def pluck(self, freq: float, velocity: float = 0.8) -> None:
        velocity = max(0.15, min(1.0, velocity))
        sound = self._render(freq)
        channel = pygame.mixer.find_channel(True)
        if channel is not None:
            channel.set_volume(velocity)
            channel.play(sound)
