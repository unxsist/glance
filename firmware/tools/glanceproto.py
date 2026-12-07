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
