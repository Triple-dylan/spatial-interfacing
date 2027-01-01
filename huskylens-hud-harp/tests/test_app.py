import os
os.environ.setdefault("SDL_VIDEODRIVER", "dummy")
os.environ.setdefault("SDL_AUDIODRIVER", "dummy")
os.environ.setdefault("PYGAME_HIDE_SUPPORT_PROMPT", "1")

import struct
import threading
import time
import pty

import pytest
import pygame
import main
from husky_protocol import HuskyUART, packet, parse_hand


class FakeUART:
    """Minimal serial stand-in fed by hand-written response bytes."""

    def __init__(self, data=b""):
        self._buf = bytearray(data)
        self.in_waiting = 0

    def write(self, data):
        return len(data)

    def reset_input_buffer(self):
        pass

    def close(self):
        pass

    def read(self, size=1):
        if not self._buf:
            time.sleep(0.01)
            return b""
        out = bytes(self._buf[:size])
        del self._buf[:size]
        return out


def make_protocol_driver(response=b""):
    driver = object.__new__(HuskyUART)
    driver.debug = False
    driver.header_size = 14
    driver._trace = False
    driver.uart = FakeUART(response)
    return driver


def make_hand(x=600, y=400, ratio=0.1):
    pts = [(x, y)] * 21
    pts[main.WRIST] = (x, y + 100)
    pts[main.MIDDLE_MCP] = (x, y)
    pts[main.INDEX_TIP] = (x, y)
    pts[main.THUMB_TIP] = (x + ratio * 100, y)
    return pts


class Source:
    value = (None, None)

    def poll(self):
        return self.value


@pytest.fixture(scope="module")
def shared_app():
    app = main.App(Source())
    yield app
    pygame.quit()


@pytest.fixture
def app(shared_app, monkeypatch):
    a = shared_app
    monkeypatch.setattr(main, "SMOOTHING", 1.0)
    a.source = Source()
    a.mode = "harp"
    a.keypoints = None
    a.prev_tip = None
    a.pinch = False
    a.dragging = False
    a.win_rect = pygame.Rect(440, 240, 400, 320)
    a.notes = []
    monkeypatch.setattr(a.synth, "pluck", lambda f, v=0.8: a.notes.append(main.SCALE.index(f)))
    return a


def feed(a, pts, held=None):
    a.source.value = (pts, held)
    a.update_hand()


def test_pinch_hysteresis_and_lost_hand(app):
    expected = [
        (0.40, False, False),
        (0.31, True, True),
        (0.40, True, False),
        (0.44, True, False),
        (0.46, False, False),
        (0.40, False, False),
        (0.20, True, True),
    ]
    for ratio, pinch, started in expected:
        feed(app, make_hand(ratio=ratio))
        assert (app.pinch, app.pinch_started) == (pinch, started)
    feed(app, None)
    assert not app.pinch and app.keypoints is None and app.prev_tip is None


def test_smoothing(app, monkeypatch):
    feed(app, make_hand(x=200))
    monkeypatch.setattr(main, "SMOOTHING", 0.5)
    feed(app, make_hand(x=400))
    assert app.keypoints[main.INDEX_TIP] == (300, 400)


def test_string_crossings():
    c = main.App.crosses_string
    assert c((150, 400), (170, 400), 160)
    assert c((170, 400), (150, 400), 160)
    assert c((150, 400), (160, 400), 160)
    assert not c((160, 400), (160, 400), 160)
    assert not c((160, 400), (170, 400), 160)
    assert not c((160, 400), (150, 400), 160)
    assert not c((150, 50), (170, 50), 160)
    # The intersection, rather than the endpoint, determines whether it sounded.
    assert c((150, 670), (250, 750), 160)
    assert not c((150, 700), (250, 500), 160)


def test_harp_fast_sweep_and_open_hand(app):
    feed(app, make_hand(x=100), held=False)
    app.update_harp()
    feed(app, make_hand(x=200), held=False)
    app.update_harp()
    assert app.notes == []
    feed(app, make_hand(x=1000), held=True)
    app.update_harp()
    assert app.notes == [i for i, x in enumerate(app.string_xs()) if 200 < x <= 1000]
    feed(app, None)
    feed(app, make_hand(x=100), held=True)
    app.update_harp()
    assert len(app.notes) == len([x for x in app.string_xs() if 200 < x <= 1000])


def test_hud_drag(app):
    app.mode = "hud"

    def step(x, y, held):
        feed(app, make_hand(x=x, y=y), held=held)
        app.update_hud()

    step(300, 300, True)  # start outside
    step(500, 300, True)
    assert not app.dragging
    step(500, 300, False)
    step(500, 300, True)
    assert app.dragging
    step(700, 400, True)
    assert tuple(app.win_rect.topleft) == (640, 340)
    step(2000, 2000, True)
    assert tuple(app.win_rect.topleft) == (880, 480)
    step(700, 400, False)
    assert not app.dragging
    before = app.win_rect.copy()
    step(100, 100, False)
    assert app.win_rect == before


def result_payload(header):
    base = struct.pack("<BBhhhh", 0, 8, 320, 240, 100, 200)
    if header == 14:
        base += struct.pack("<f", 0.9)
    coords = [v for i in range(21) for v in (100 + i * 10, 200 + i * 5)]
    name = b"Hand"
    return base + bytes([len(name)]) + name + b"\x00" + struct.pack("<42h", *coords)


@pytest.mark.parametrize("header", [10, 14])
def test_decode_protocol_hand(header):
    payload = result_payload(header)
    hand = parse_hand(payload, header)
    assert main.HuskySource._keypoints(hand) == [
        (100 + i * 10, 200 + i * 5) for i in range(21)
    ]
    assert parse_hand(payload[:3], header) is None
    assert main.HuskySource._keypoints(parse_hand(payload[:-4], header)) is None


def test_pyhuskylens_named_attributes():
    from pyhuskylens import Hand, ALGORITHM_HAND_RECOGNITION_V2
    assert ALGORITHM_HAND_RECOGNITION_V2 == 8
    coords = [v for i in range(21) for v in (100 + i, 200 + i)]
    hand = Hand(320, 240, 100, 200, 0, 90, "", "", coords)
    assert main.HuskySource._keypoints(hand) == [(100 + i, 200 + i) for i in range(21)]
    incomplete = Hand(320, 240, 100, 200, 0, 90, "", "", coords[:4])
    assert main.HuskySource._keypoints(incomplete) is None


def test_protocol_bad_checksum():
    # 55 aa | cmd=1a algo=00 len=02 | payload 00 00 | wrong checksum ff
    frame = bytes([0x55, 0xAA, 0x1A, 0x00, 0x02, 0x00, 0x00, 0xFF])
    driver = make_protocol_driver(frame)
    with pytest.raises(ValueError, match="checksum"):
        driver._read(timeout=0.2)


def test_protocol_truncated_frame():
    # Declares 10 payload bytes but only three follow before the stream ends.
    frame = bytes([0x55, 0xAA, 0x1B, 0x08, 0x0A, 0x00, 0x00, 0x01])
    driver = make_protocol_driver(frame)
    with pytest.raises(TimeoutError):
        driver._read(timeout=0.15)


def test_protocol_read_timeout():
    driver = make_protocol_driver(b"")
    with pytest.raises(TimeoutError):
        driver._read(timeout=0.12)


@pytest.mark.parametrize("header,driver", [(14, "dfrobot"), (10, "dfrobot"), (10, "pyhuskylens")])
def test_serial_camera_simulator(header, driver, monkeypatch):
    master, slave = pty.openpty()
    port = os.ttyname(slave)
    stop = threading.Event()
    requests = []

    def serve():
        import select
        buf = b""
        while not stop.is_set():
            if not select.select([master], [], [], 0.05)[0]:
                continue
            try:
                buf += os.read(master, 1024)
            except OSError:
                break
            while len(buf) >= 6 and len(buf) >= buf[4] + 6:
                frame, buf = buf[:buf[4] + 6], buf[buf[4] + 6:]
                requests.append(frame)
                cmd = frame[2]
                if cmd in (0x00, 0x0A) and frame[3] == 0:
                    if header == 14 and frame[4] != 14:
                        continue
                    if header == 10 and cmd == 0x00 and frame[4] != 0:
                        continue
                    os.write(master, packet(0x1A, 0, bytes(header) + bytes(2)))
                elif cmd == 0x01 and frame[3] == 8:
                    info = struct.pack("<BBhhhh", 0, 0, 1, 0, 1, 0)
                    if header == 14:
                        info += bytes(4)
                    os.write(master, packet(0x1B, 8, info) + packet(0x1C, 8, result_payload(header)))

    t = threading.Thread(target=serve, daemon=True)
    t.start()
    monkeypatch.setattr(main, "MIRROR", False)
    source = None
    try:
        source = main.HuskySource(port, driver=driver)
        if driver == "pyhuskylens":
            assert source.hl.connected
        pts, held = source.poll()
        assert held is None
        assert pts == [main.cam_to_win(100 + i * 10, 200 + i * 5) for i in range(21)]
        assert any(r[2] == 0x0A and r[5] == 8 for r in requests)
    finally:
        if source is not None:
            source.close()
        stop.set()
        t.join(timeout=1)
        os.close(master)
        os.close(slave)


def test_runs_silent_without_sound_device(monkeypatch):
    def no_device(*args, **kwargs):
        raise pygame.error("no audio device")

    monkeypatch.setattr(pygame.mixer, "init", no_device)
    assert main.init_audio() is False


def test_no_port_starts_mouse_mode(monkeypatch):
    started = []

    class FakeApp:
        def __init__(self, source):
            started.append(source)

        def run(self):
            pass

    monkeypatch.setattr(main, "App", FakeApp)
    monkeypatch.setattr(main.sys, "argv", ["main.py"])
    main.main()
    assert isinstance(started[0], main.MouseSource)

    monkeypatch.setattr(main.sys, "argv", ["main.py", "--source", "husky"])
    with pytest.raises(SystemExit):
        main.main()
