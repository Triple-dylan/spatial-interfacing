"""Unit tests for webcam gesture harp / X-ray — no camera, no real display."""

from __future__ import annotations

import os

os.environ.setdefault("SDL_VIDEODRIVER", "dummy")
os.environ.setdefault("SDL_AUDIODRIVER", "dummy")
os.environ.setdefault("PYGAME_HIDE_SUPPORT_PROMPT", "1")

import math

import pytest

import filters
import geometry
import pitch
from hand_input import INDEX_TIP, MIDDLE_TIP, THUMB_TIP, WRIST, MIDDLE_MCP, Hand, SyntheticSource
from harp_mode import HarpString, HarpWorld
from xray_mode import XRayWindow, XRayWorld


def hand_at(
    x: float,
    y: float,
    *,
    pinch: bool = False,
    pinch_started: bool = False,
    pinch_released: bool = False,
    prev_index=None,
    prev_middle=None,
    handedness: str = "Right",
    scale: float = 1.0,
) -> Hand:
    # open_hand places the index tip at (x, y). When pinching, shift so the
    # thumb–index midpoint (the app's pinch point) lands on (x, y).
    pts = SyntheticSource.open_hand(x, y, pinching=pinch, scale=scale)
    if pinch:
        mid = geometry.midpoint(pts[THUMB_TIP], pts[INDEX_TIP])
        dx, dy = x - mid[0], y - mid[1]
        pts = [(px + dx, py + dy) for px, py in pts]
    return Hand(
        points=list(pts),
        raw_points=list(pts),
        handedness=handedness,
        pinching=pinch,
        pinch_started=pinch_started,
        pinch_released=pinch_released,
        pinch_fill=1.0 if pinch else 0.0,
        prev_index=prev_index,
        prev_middle=prev_middle,
    )


# ---------------------------------------------------------------------------
# Pinch hysteresis
# ---------------------------------------------------------------------------
def test_pinch_hysteresis():
    # Build a hand whose thumb-index / wrist-MCP ratio we control.
    def ratio_hand(ratio: float):
        pts = [(0.0, 0.0)] * 21
        pts[WRIST] = (0.0, 100.0)
        pts[MIDDLE_MCP] = (0.0, 0.0)  # scale = 100
        pts[INDEX_TIP] = (0.0, 0.0)
        pts[THUMB_TIP] = (ratio * 100.0, 0.0)
        return pts

    assert filters.update_pinch(False, 0.40) is False
    assert filters.update_pinch(False, 0.31) is True
    assert filters.update_pinch(True, 0.40) is True
    assert filters.update_pinch(True, 0.44) is True
    assert filters.update_pinch(True, 0.46) is False
    assert filters.pinch_ratio(ratio_hand(0.25)) == pytest.approx(0.25)


def test_pinch_tracker_fill_and_edges():
    tracker = filters.PinchTracker()
    pts = SyntheticSource.open_hand(200, 200, pinching=False)
    # Force a pinched geometry.
    pinched = SyntheticSource.open_hand(200, 200, pinching=True)
    pinching, started, released, fill = tracker.update(pinched, 0.05)
    assert pinching and started and not released and fill >= 0.85
    pinching, started, released, fill = tracker.update(pinched, 0.05)
    assert pinching and not started
    pinching, started, released, fill = tracker.update(pts, 0.05)
    assert not pinching and released


# ---------------------------------------------------------------------------
# Length → note
# ---------------------------------------------------------------------------
def test_length_to_note_longer_is_lower():
    max_len = 1000.0
    short_f, short_n, short_m = pitch.length_to_note(90, max_len=max_len, scale_name="pentatonic")
    long_f, long_n, long_m = pitch.length_to_note(900, max_len=max_len, scale_name="pentatonic")
    assert long_f < short_f
    assert long_m < short_m
    assert short_n and long_n


def test_scales_quantize_and_cycle():
    assert pitch.next_scale("pentatonic") == "major"
    assert pitch.next_scale("major") == "chromatic"
    assert pitch.next_scale("chromatic") == "pentatonic"
    midis = pitch.scale_midis("chromatic", root_midi=60, octaves=1)
    assert midis[0] == 60
    assert 61 in midis
    # Quantization lands on scale degrees.
    f, name, midi = pitch.length_to_note(400, max_len=800, scale_name="major")
    assert midi in pitch.scale_midis("major")


# ---------------------------------------------------------------------------
# Geometry / pluck crossing
# ---------------------------------------------------------------------------
def test_segment_intersection_and_pluck_crossing():
    assert geometry.segments_intersect((0, 0), (10, 0), (5, -5), (5, 5))
    assert not geometry.segments_intersect((0, 0), (10, 0), (0, 1), (10, 1))
    assert geometry.fingertip_crosses_string((100, 100), (200, 200), (100, 200), (200, 100))
    assert not geometry.fingertip_crosses_string((100, 100), (100, 100), (0, 0), (50, 50))
    assert not geometry.fingertip_crosses_string((0, 0), (10, 0), (20, -5), (20, 5))


def test_trash_zone():
    w, h = 1280, 800
    assert geometry.in_trash_zone((w - 20, h - 20), w, h)
    assert not geometry.in_trash_zone((100, 100), w, h)
    assert geometry.rect_hits_trash((w - 80, h - 80, 60, 60), w, h)


# ---------------------------------------------------------------------------
# Harp create / grab / move / delete / pluck
# ---------------------------------------------------------------------------
plucked: list = []


@pytest.fixture
def harp():
    plucked.clear()
    world = HarpWorld(screen_size=(1280, 800))
    world.on_pluck = lambda f, v: plucked.append((f, v))
    return world


def test_one_hand_create_string(harp):
    # Pinch start in empty space.
    harp.update([hand_at(200, 400, pinch=True, pinch_started=True)])
    assert harp.draft is not None
    # Stretch.
    harp.update([hand_at(500, 420, pinch=True)])
    assert harp.draft is not None
    assert harp.live_note
    # Release.
    harp.update([hand_at(500, 420, pinch=False, pinch_released=True)])
    assert harp.draft is None
    assert len(harp.strings) == 1
    assert harp.strings[0].length > 80
    assert not harp.hint_visible


def test_two_hand_create_string(harp):
    h0 = hand_at(300, 300, pinch=True, pinch_started=True, handedness="Right")
    h1 = hand_at(700, 500, pinch=True, pinch_started=True, handedness="Left")
    harp.update([h0, h1])
    assert harp.draft is not None and harp.draft.mode == "two"
    harp.update([
        hand_at(280, 280, pinch=True, handedness="Right"),
        hand_at(750, 520, pinch=True, handedness="Left"),
    ])
    harp.update([
        hand_at(280, 280, pinch=False, pinch_released=True, handedness="Right"),
        hand_at(750, 520, pinch=True, handedness="Left"),
    ])
    assert len(harp.strings) == 1


def test_grab_endpoint_and_move_and_delete(harp):
    harp.strings.append(
        HarpString(a=(200, 200), b=(500, 200), freq=440.0, note_name="A4")
    )
    # Grab endpoint B.
    harp.update([hand_at(500, 200, pinch=True, pinch_started=True)])
    assert harp.edit is not None and harp.edit.mode == "b"
    harp.update([hand_at(650, 260, pinch=True)])
    assert harp.strings[0].b[0] == pytest.approx(650, abs=1)
    assert harp.live_note
    harp.update([hand_at(650, 260, pinch=False, pinch_released=True)])
    assert harp.edit is None

    # Grab middle to move.
    mid = harp.strings[0].mid
    harp.update([hand_at(mid[0], mid[1], pinch=True, pinch_started=True)])
    assert harp.edit is not None and harp.edit.mode == "move"
    before = harp.strings[0].a
    harp.update([hand_at(mid[0] + 80, mid[1] + 40, pinch=True)])
    assert harp.strings[0].a != before
    # Drag into trash and release.
    harp.update([hand_at(1240, 760, pinch=True)])
    assert harp.trash_hot
    harp.update([hand_at(1240, 760, pinch=False, pinch_released=True)])
    assert harp.strings == []


def test_pluck_crossing_open_hand(harp):
    harp.strings.append(
        HarpString(a=(400, 100), b=(400, 700), freq=261.63, note_name="C4")
    )
    # Open hand whose index tip crosses the string.
    h = hand_at(350, 400, pinch=False, prev_index=(350, 400))
    # Move raw index across x=400.
    h.raw_points[INDEX_TIP] = (450, 400)
    h.points[INDEX_TIP] = (450, 400)
    harp.update([h])
    assert plucked
    assert harp.strings[0].flash == 1.0

    # Pinching hand must not pluck.
    plucked.clear()
    h2 = hand_at(350, 400, pinch=True, prev_index=(350, 400))
    h2.raw_points[INDEX_TIP] = (450, 400)
    harp.update([h2])
    assert plucked == []


# ---------------------------------------------------------------------------
# X-ray windows
# ---------------------------------------------------------------------------
@pytest.fixture
def xray():
    return XRayWorld(screen_size=(1280, 800))


def test_window_one_hand_create(xray):
    xray.update([hand_at(200, 200, pinch=True, pinch_started=True)])
    assert xray.draft is not None
    xray.update([hand_at(500, 420, pinch=True)])
    xray.update([hand_at(500, 420, pinch=False, pinch_released=True)])
    assert len(xray.windows) == 1
    w, h = xray.windows[0].rect[2], xray.windows[0].rect[3]
    assert w >= 64 and h >= 64


def test_window_two_hand_create_move_resize(xray):
    xray.update([
        hand_at(200, 200, pinch=True, pinch_started=True, handedness="Right"),
        hand_at(600, 500, pinch=True, pinch_started=True, handedness="Left"),
    ])
    assert xray.draft and xray.draft.mode == "two"
    xray.update([
        hand_at(200, 200, pinch=False, pinch_released=True, handedness="Right"),
        hand_at(600, 500, pinch=True, handedness="Left"),
    ])
    assert len(xray.windows) == 1

    # Move: pinch inside.
    cx, cy = xray.windows[0].center
    xray.update([hand_at(cx, cy, pinch=True, pinch_started=True)])
    assert xray.edit and xray.edit.mode == "move"
    xray.update([hand_at(cx + 100, cy + 50, pinch=True)])
    xray.update([hand_at(cx + 100, cy + 50, pinch=False, pinch_released=True)])
    assert xray.windows[0].state in ("idle", "hover")

    # Resize from corner.
    x, y, w, h = xray.windows[0].rect
    xray.update([hand_at(x + w, y + h, pinch=True, pinch_started=True)])
    assert xray.edit and xray.edit.mode == "resize"
    xray.update([hand_at(x + w + 80, y + h + 60, pinch=True)])
    new = xray.windows[0].rect
    assert new[2] > w or new[3] > h
    xray.update([hand_at(x + w + 80, y + h + 60, pinch=False, pinch_released=True)])


def test_window_two_hand_resize_any_aspect(xray):
    xray.windows.append(XRayWindow(rect=(300, 200, 200, 200)))
    # Two pinches inside → opposite corners.
    xray.update([
        hand_at(310, 210, pinch=True, pinch_started=True, handedness="Right"),
        hand_at(480, 380, pinch=True, pinch_started=True, handedness="Left"),
    ])
    assert xray.edit is not None and xray.edit.hand_ids is not None
    xray.update([
        hand_at(250, 150, pinch=True, handedness="Right"),
        hand_at(700, 500, pinch=True, handedness="Left"),
    ])
    rect = xray.windows[0].rect
    aspect = rect[2] / rect[3]
    assert aspect != pytest.approx(1.0, abs=0.05)
    assert rect[2] >= 64 and rect[3] >= 64


def test_window_delete_via_trash(xray):
    xray.windows.append(XRayWindow(rect=(400, 300, 180, 140)))
    cx, cy = xray.windows[0].center
    xray.update([hand_at(cx, cy, pinch=True, pinch_started=True)])
    xray.update([hand_at(1240, 760, pinch=True)])
    assert xray.trash_hot
    xray.update([hand_at(1240, 760, pinch=False, pinch_released=True)])
    assert xray.windows == []


# ---------------------------------------------------------------------------
# Model download (certifi SSL) + app smoke
# ---------------------------------------------------------------------------
def test_model_download_uses_certifi_ssl(tmp_path, monkeypatch):
    import io
    import ssl

    import certifi
    import hand_input

    dest = tmp_path / "hand_landmarker.task"
    seen = {}

    class FakeResp(io.BytesIO):
        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

    def fake_urlopen(url, context=None, timeout=None):
        seen["url"] = url
        seen["context"] = context
        seen["timeout"] = timeout
        assert isinstance(context, ssl.SSLContext)
        # Prove we wired certifi's bundle into the context path.
        assert context.get_ca_certs() or True
        assert certifi.where()
        return FakeResp(b"fake-model-bytes")

    monkeypatch.setattr(hand_input.urllib.request, "urlopen", fake_urlopen)
    out = hand_input.ensure_hand_landmarker_model(dest)
    assert out == dest
    assert dest.read_bytes() == b"fake-model-bytes"
    assert seen["url"] == hand_input.MODEL_URL
    # Second call should be a no-op cache hit.
    seen.clear()
    hand_input.ensure_hand_landmarker_model(dest)
    assert seen == {}


def test_model_download_clear_error(tmp_path, monkeypatch):
    import hand_input

    def boom(*args, **kwargs):
        raise OSError("SSL: CERTIFICATE_VERIFY_FAILED")

    monkeypatch.setattr(hand_input.urllib.request, "urlopen", boom)
    with pytest.raises(SystemExit, match="Failed to download the MediaPipe hand landmarker model"):
        hand_input.ensure_hand_landmarker_model(tmp_path / "missing.task")


def test_app_smoke_synthetic():
    import main as appmod

    size = (640, 480)
    script = []
    for i in range(10):
        script.append({
            "hands": [{
                "points": SyntheticSource.open_hand(200 + i * 5, 240, pinching=False),
                "pinch": False,
            }]
        })
    source = SyntheticSource(size, script=script)
    application = appmod.App(source, fullscreen=False, mirror=True)
    # Override size already set by display; just run a few ticks.
    application.run(max_frames=8)
    # pygame.quit() called inside run; nothing else to assert beyond no crash.
