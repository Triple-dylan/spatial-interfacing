#!/usr/bin/env bash
# Test-only fake ffmpeg for Gesture Studio.
# Streams FAKE_FFMPEG_FRAMES BGRA 1280x720 frames, optionally spews stderr, then hangs.
# Ignores SIGTERM when FAKE_FFMPEG_IGNORE_TERM=1 so SIGKILL fallback can be proven.
set -eu
WIDTH=1280
HEIGHT=720
BYTES=$((WIDTH * HEIGHT * 4))
FRAMES="${FAKE_FFMPEG_FRAMES:-3}"
HANG="${FAKE_FFMPEG_HANG:-1}"
STDERR_BYTES="${FAKE_FFMPEG_STDERR_BYTES:-0}"
IGNORE_TERM="${FAKE_FFMPEG_IGNORE_TERM:-0}"
STALL_AFTER="${FAKE_FFMPEG_STALL_AFTER:-0}"

# Consume argv like real ffmpeg.
while [[ $# -gt 0 ]]; do shift; done

if [[ "$IGNORE_TERM" == "1" ]]; then
  trap '' TERM
fi

if [[ "$STDERR_BYTES" -gt 0 ]]; then
  # Spew without blocking forever if the parent drains.
  head -c "$STDERR_BYTES" /dev/zero | tr '\0' 'E' >&2 || true
fi

i=0
while [[ "$i" -lt "$FRAMES" ]]; do
  head -c "$BYTES" /dev/zero
  i=$((i + 1))
  if [[ "$STALL_AFTER" -gt 0 && "$i" -ge "$STALL_AFTER" ]]; then
    # Stop producing frames but keep the process alive (and pipes open).
    while true; do sleep 3600; done
  fi
done

if [[ "$HANG" == "1" ]]; then
  while true; do sleep 3600; done
fi
