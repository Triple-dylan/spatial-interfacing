#!/usr/bin/env bash
# Test-only fake ffmpeg for Gesture Studio.
# Streams FAKE_FFMPEG_FRAMES BGRA 1280x720 frames, optionally spews stderr, then hangs.
# Ignores SIGTERM when FAKE_FFMPEG_IGNORE_TERM=1 so SIGKILL fallback can be proven.
# Hang paths use `exec` or a busy-loop so no orphaned `sleep` children outlive this PID.
set -eu
# Install SIGTERM ignore before argv parse so teardown cannot race the trap.
if [[ "${FAKE_FFMPEG_IGNORE_TERM:-0}" == "1" ]]; then
  trap '' TERM
fi
# Signal that the trap (or default disposition) is installed before any frame I/O.
echo "fake-ffmpeg-ready" >&2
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

if [[ "$STDERR_BYTES" -gt 0 ]]; then
  # Spew without blocking forever if the parent drains (>64KB exercises the ring).
  head -c "$STDERR_BYTES" /dev/zero | tr '\0' 'E' >&2 || true
fi

hang_forever() {
  if [[ "$IGNORE_TERM" == "1" ]]; then
    # Busy-wait in THIS process so SIGKILL leaves no children.
    while true; do :; done
  else
    # Replace the shell — recorded PID is sleep; no orphaned child.
    exec sleep 3600
  fi
}

i=0
while [[ "$i" -lt "$FRAMES" ]]; do
  head -c "$BYTES" /dev/zero
  i=$((i + 1))
  if [[ "$STALL_AFTER" -gt 0 && "$i" -ge "$STALL_AFTER" ]]; then
    # Stop producing frames but keep the process (and pipes) alive.
    hang_forever
  fi
done

if [[ "$HANG" == "1" ]]; then
  hang_forever
fi
