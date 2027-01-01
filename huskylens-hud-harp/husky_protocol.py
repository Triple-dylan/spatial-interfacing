"""Minimal HuskyLens 2 UART driver based on DFRobot's HuskyLens2_Protocol.md.

DFRobot protocol V0.4 (2026-10-29) uses a 14-byte fixed result header.
Earlier HuskyLens 2 firmware used 10 bytes; that layout is also decoded.
"""
import struct
import time
from types import SimpleNamespace


def packet(command, algorithm=0, data=b""):
    body = bytes([0x55, 0xAA, command, algorithm, len(data)]) + bytes(data)
    return body + bytes([sum(body) & 0xFF])


def parse_hand(block, header_size):
    """Decode a RETURN_BLOCK payload into a hand with 21+ coordinate pairs."""
    if len(block) < header_size + 2:
        return None
    x, y, width, height = struct.unpack_from("<hhhh", block, 2)
    offset = header_size
    strings = []
    for _ in range(2):
        if offset >= len(block):
            return None
        size = block[offset]
        offset += 1
        if offset + size > len(block):
            return None
        strings.append(block[offset:offset + size].decode("utf-8", errors="replace"))
        offset += size
    private = block[offset:]
    coords = struct.unpack("<%dh" % (len(private) // 2), private[:len(private) // 2 * 2])
    return SimpleNamespace(
        ID=block[0], x=x, y=y, width=width, height=height,
        name=strings[0], content=strings[1],
        keypoints=list(zip(coords[0::2], coords[1::2])),
    )


class HuskyUART:
    def __init__(self, port, baud=115200, debug=False, arduino=False):
        import serial
        try:
            self.uart = serial.Serial(port, baud, timeout=0.05, write_timeout=1)
        except serial.SerialException as exc:
            raise SystemExit("Could not open serial port %s: %s" % (port, exc))
        if arduino:
            # Opening the serial port resets the Arduino UNO.
            time.sleep(2.0)
        self.debug = debug
        self.header_size = 14
        self._trace = debug

    def close(self):
        self.uart.close()

    def _write(self, command, algorithm=0, data=b""):
        data_out = packet(command, algorithm, data)
        if self._trace:
            print("tx:", data_out.hex(" "))
        self.uart.reset_input_buffer()
        self.uart.write(data_out)

    def _read_exact(self, size, deadline):
        out = bytearray()
        while len(out) < size:
            if time.monotonic() >= deadline:
                raise TimeoutError("HuskyLens response timed out")
            waiting = self.uart.in_waiting
            chunk = self.uart.read(min(size - len(out), waiting) if waiting else 1)
            out.extend(chunk)
        return bytes(out)

    def _read(self, timeout=0.3):
        deadline = time.monotonic() + timeout
        previous = None
        while True:
            b = self._read_exact(1, deadline)[0]
            if previous == 0x55 and b == 0xAA:
                break
            previous = b
        head = self._read_exact(3, deadline)
        payload = self._read_exact(head[2], deadline)
        checksum = self._read_exact(1, deadline)
        frame = b"\x55\xaa" + head + payload + checksum
        if self._trace:
            print("rx:", frame.hex(" "))
        if (sum(frame[:-1]) & 0xFF) != checksum[0]:
            raise ValueError("HuskyLens checksum mismatch")
        return head[0], head[1], payload

    def _request(self, expected, command, data=b"", timeout=0.7):
        self._write(command, 0, data)
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            cmd, _, payload = self._read(max(0.001, deadline - time.monotonic()))
            if cmd == expected:
                if len(payload) < 2:
                    return False
                if payload[1] != 0:
                    print("WARNING: HuskyLens rejected command 0x%02X (result %d)." %
                          (command, payload[1]))
                    return False
                return True
        return False

    def knock(self):
        # Try the current DFRobot handshake, then the older empty handshake.
        for header_size in (14, 10):
            self.header_size = header_size
            data = bytes([1]) + bytes(13) if header_size == 14 else b""
            try:
                self._write(0x00, 0, data)
                deadline = time.monotonic() + 0.7
                while time.monotonic() < deadline:
                    cmd, _, payload = self._read(max(0.001, deadline - time.monotonic()))
                    if cmd != 0x1A:
                        continue
                    if len(payload) < 2 or payload[1] != 0:
                        break
                    # An empty-string RETURN_ARGS is 16 bytes now, 12 before.
                    if len(payload) == 12:
                        self.header_size = 10
                    elif len(payload) >= 16:
                        self.header_size = 14
                    return True
            except (TimeoutError, ValueError) as exc:
                if self.debug:
                    print("knock:", exc)
        self.header_size = 14
        return False

    def set_alg(self, algorithm):
        data = bytes([algorithm]) + bytes(self.header_size - 1)
        try:
            return self._request(0x1A, 0x0A, data, timeout=3.0)
        except (TimeoutError, ValueError) as exc:
            if self.debug:
                print("set algorithm:", exc)
            return False

    def get_hands(self, trace=False):
        self._trace = self.debug and trace
        try:
            self._write(0x01, 8)
            deadline = time.monotonic() + 0.3
            while True:
                cmd, algo, info = self._read(max(0.001, deadline - time.monotonic()))
                if cmd == 0x1B:
                    break
            if len(info) not in (10, 14):
                raise ValueError("Unexpected HuskyLens info length: %d" % len(info))
            self.header_size = len(info)
            total = struct.unpack_from("<h", info, 2)[0]
            blocks = struct.unpack_from("<h", info, 6)[0]
            if total < 0 or blocks < 0 or total > 30 or blocks > 30:
                raise ValueError("Invalid HuskyLens result count")
            hands = []
            for _ in range(total):
                cmd, algo, data = self._read(0.3)
                if cmd != 0x1C or algo not in (0, 8):
                    continue
                if self.header_size == 14 and len(data) > 1 and data[1] != 8:
                    continue
                hand = parse_hand(data, self.header_size)
                if hand is not None and len(hands) < blocks:
                    hands.append(hand)
            return hands
        finally:
            self._trace = self.debug
