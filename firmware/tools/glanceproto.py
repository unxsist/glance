"""Minimal Glance wire protocol for bring-up scripts (see docs/protocol.md)."""

def crc16(data):
    crc = 0xFFFF
    for b in data:
        crc ^= b << 8
        for _ in range(8):
            crc = ((crc << 1) ^ 0x1021) & 0xFFFF if crc & 0x8000 else (crc << 1) & 0xFFFF
    return crc

def cobs_encode(data):
    out = bytearray(); block = bytearray()
    for b in data:
        if b == 0:
            out.append(len(block) + 1); out += block; block = bytearray()
        else:
            block.append(b)
            if len(block) == 254:
                out.append(255); out += block; block = bytearray()
    out.append(len(block) + 1); out += block
    return bytes(out)

def cobs_decode(data):
    out = bytearray(); i = 0
    while i < len(data):
        code = data[i]
        if code == 0: return None
        out += data[i + 1:i + code]
        i += code
        if code < 255 and i < len(data): out.append(0)
    return bytes(out)

def packet(kind, payload=b""):
    body = bytes([kind]) + payload
    c = crc16(body)
    return b"\x00" + cobs_encode(body + bytes([c >> 8, c & 0xFF])) + b"\x00"

class Reader:
    def __init__(self): self.buf = bytearray()
    def feed(self, data):
        """Returns the valid (type, payload) packets completed by data."""
        found = []
        for b in data:
            if b != 0:
                self.buf.append(b); continue
            frame, self.buf = bytes(self.buf), bytearray()
            if len(frame) < 4: continue
            body = cobs_decode(frame)
            if body and len(body) >= 3 and crc16(body[:-2]) == (body[-2] << 8 | body[-1]):
                found.append((body[0], body[1:-2]))
        return found

DEFAULT_BAUD = 921600
SPEED_REPLY = 0x87
BYE_PACKET = packet(0x0B)

class SpeedFollower:
    """Keeps a bridge's own port at the rate the board is at (protocol.md 9).

    The host's rate changes do not reach a port behind a pipe, so the bridge
    watches the traffic: it switches up after passing on an accepted
    SPEED_REPLY, and back to 921600 after BYE or when the board has gone
    quiet long enough to have fallen back by itself (it sends LIGHT every
    2 s). `set_baud(rate)` changes the real port.
    """
    def __init__(self, set_baud, clock):
        self.set_baud, self.clock = set_baud, clock
        self.reader = Reader()
        self.baud = DEFAULT_BAUD
        self.heard = clock()
        self.tail = b""

    def from_board(self, data):
        """Call after passing `data` on to the host."""
        now = self.clock()
        for kind, payload in self.reader.feed(data):
            self.heard = now
            if kind == SPEED_REPLY and len(payload) >= 5 and payload[4] == 0:
                self._switch(int.from_bytes(payload[:4], "little"))

    def from_host(self, data):
        """Call after writing `data` to the board."""
        seen = self.tail + data
        self.tail = seen[-(len(BYE_PACKET) - 1):]
        if self.baud != DEFAULT_BAUD and BYE_PACKET[1:] in seen:
            self._switch(DEFAULT_BAUD)

    def poll(self):
        """Call often: falls back when the board has been silent for 3 s."""
        if self.baud != DEFAULT_BAUD and self.clock() - self.heard > 3.0:
            self._switch(DEFAULT_BAUD)

    def _switch(self, baud):
        if baud == self.baud:
            return
        self.baud = baud
        self.heard = self.clock()
        self.reader = Reader()
        self.set_baud(baud)
