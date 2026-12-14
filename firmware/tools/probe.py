"""Talk to a Glance board (default COM3): print boot text, LOG and INFO packets.

  probe.py [PORT] [SECONDS] [--reset] [--send config:KEY:VALUE] [--send reboot] [--hello]
"""
import re, serial, struct, sys, time
from glanceproto import packet, Reader

args = sys.argv[1:]
seconds = next((float(a) for a in args if a[0].isdigit()), 4.0)
sends = [args[i + 1] for i, a in enumerate(args) if a == "--send"]
p = serial.Serial(); p.port = next((a for a in args if a.upper().startswith("COM") or a.startswith("/dev/")), "COM3"); p.baudrate = 921600; p.timeout = 0.05
p.dtr = False; p.rts = False; p.open()
if "--reset" in args:
    p.rts = True; time.sleep(0.1); p.rts = False
reader = Reader(); start = time.time(); end = start + seconds
names = {0x81: "INFO", 0x82: "ACK", 0x83: "TOUCH", 0x84: "BUTTON", 0x85: "LIGHT", 0x86: "LOG"}
pending = []
if "--hello" in args: pending.append((1.5, packet(0x01, b"\x01\x00")))
at = 0.3
for s in sends:
    parts = s.split(":")
    if parts[0] == "config": pending.append((at, packet(0x09, struct.pack("<Bi", int(parts[1]), int(parts[2])))))
    elif parts[0] == "reboot": pending.append((at, packet(0x0A)))
    at += 0.3
text = b""
while time.time() < end:
    now = time.time() - start
    for item in [x for x in pending if x[0] <= now]:
        p.write(item[1]); pending.remove(item)
    data = p.read(4096)
    text += data
    for kind, payload in reader.feed(data):
        t = "%5.2f" % now
        if kind == 0x86:
            print(t, "LOG", payload[0], payload[1:].decode("utf8", "replace"))
        elif kind == 0x81 and len(payload) >= 34:
            proto, a, b, c, w, h, panel, touch = struct.unpack_from("<BBBBHHBB", payload, 0)
            flags = payload[18]; panel_id, reason = struct.unpack_from("<IB", payload, 20)
            board_id = payload[38] if len(payload) > 38 else 0  # the 2.4" sends no board byte
            board = {0: "ESP32-2432S024", 1: "ESP32-2432S028"}.get(board_id, "board %d" % board_id)
            print(t, "INFO fw %d.%d.%d %s %dx%d panel=%d touch=%d uid=%s flags=%02x panelId=%08X reset=%d" % (a, b, c, board, w, h, panel, touch, payload[10:16].hex(), flags, panel_id, reason))
        else:
            print(t, names.get(kind, hex(kind)), payload.hex())
for line in re.findall(rb"glance: [ -~]+", text):
    print("     TEXT", line.decode())
p.close()
