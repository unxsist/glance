"""Flash a Glance board from Windows without relying on DTR/RTS timing.

Windows cannot switch DTR and RTS together, and on this board the chip samples
GPIO0 before the second line arrives. Two ways around it, tried in order:

1. Firmware 0.1.1+: hold GPIO0 low with DTR, then ask the firmware for a full
   chip reset (REBOOT mode 1). The ROM re-reads the boot pins and enters
   download mode.
2. Older firmware: wait until someone holds the BOOT button (the firmware
   reports it), then pulse EN while it is held.
"""
import sys, time
import esptool
import esptool.loader as loader
import esptool.reset as reset
from glanceproto import packet, Reader

WAIT_FOR_BUTTON = 100 * 60


def banner(port, seconds):
    port.baudrate = 115200
    end = time.time() + seconds; buf = b""
    while time.time() < end:
        buf += port.read(4096)
    return buf.decode("latin1", "replace")


class GlanceReset(reset.ResetStrategy):
    tried_soft = False

    def __init__(self, port, reset_delay=0.05, *args, **kwargs):
        super().__init__(port, reset_delay)

    def reset(self):
        p = self.port
        p.timeout = 0.05
        if not GlanceReset.tried_soft:
            GlanceReset.tried_soft = True
            p.rts = False; p.dtr = False
            p.baudrate = 921600
            p.reset_input_buffer()
            p.dtr = True                       # GPIO0 low, EN untouched
            time.sleep(0.05)
            p.write(packet(0x0A, b"\x01"))     # REBOOT, full reset
            p.flush()
            text = banner(p, 0.6)
            p.dtr = False
            if "DOWNLOAD" in text or "boot:0x3 " in text or "boot:0x03" in text:
                print("\n[rig] download mode through the firmware's full reset", flush=True)
                return
            print("\n[rig] firmware did not take the full-reset request; waiting for the BOOT button", flush=True)
        p.rts = False; p.dtr = False
        p.baudrate = 921600
        p.reset_input_buffer()
        reader = Reader(); deadline = time.time() + WAIT_FOR_BUTTON
        while time.time() < deadline:
            for kind, payload in reader.feed(p.read(256)):
                if kind == 0x84 and len(payload) >= 2 and payload[1] == 0:   # BOOT down
                    p.rts = True; time.sleep(0.1); p.rts = False              # EN pulse while it is held
                    text = banner(p, 0.4)
                    ok = "DOWNLOAD" in text
                    print("\n[rig] BOOT pressed; ROM says:", text.strip().splitlines()[-1:] , flush=True)
                    if ok: return
                    p.baudrate = 921600
        raise SystemExit("[rig] nobody pressed BOOT in time")


loader.ClassicReset = GlanceReset
loader.UnixTightReset = GlanceReset
sys.exit(esptool.main(sys.argv[1:]))
