"""Pipe a serial port to stdin/stdout, binary, for use over ssh.

  ssh beast python -u C:/beast/jobs/glance/bridge.py [COM3] [921600]

Lets a Glance engine on another machine drive a board plugged in here. The
reset lines are left alone, so the board is not restarted. The port follows
the line rate the host and board agree on (`link.fasterLine`), since the
host's own rate changes stop at the pipe; see glanceproto.SpeedFollower.
"""
import msvcrt, os, sys, threading, time
import serial
from glanceproto import SpeedFollower

port = sys.argv[1] if len(sys.argv) > 1 else "COM3"
baud = int(sys.argv[2]) if len(sys.argv) > 2 else 921600
msvcrt.setmode(sys.stdin.fileno(), os.O_BINARY)
msvcrt.setmode(sys.stdout.fileno(), os.O_BINARY)
p = serial.Serial(); p.port = port; p.baudrate = baud; p.timeout = 0.01
p.dtr = False; p.rts = False; p.open()
out = os.fdopen(sys.stdout.fileno(), "wb", buffering=0)
lock = threading.Lock()

def set_baud(rate):
    p.flush()
    p.baudrate = rate

speed = SpeedFollower(set_baud, time.monotonic)

def to_host():
    while True:
        data = p.read(4096)
        with lock:
            if data:
                out.write(data)
                speed.from_board(data)
            speed.poll()

threading.Thread(target=to_host, daemon=True).start()
fd = sys.stdin.fileno()
while True:
    data = os.read(fd, 65536)
    if not data:
        break
    with lock:
        p.write(data)
        speed.from_host(data)
p.close()
