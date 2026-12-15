#!/usr/bin/env python3
"""e2e_udp_listener.py PORT FILE SECONDS: a UDP listener on the runner for a
Wake-on-LAN test (#521). Each datagram it gets is appended to FILE as one line
of hex. It listens on every address, so an emulator's 10.0.2.2 reaches it.
Nothing is sent."""
import socket
import sys
import time

port, path, seconds = int(sys.argv[1]), sys.argv[2], float(sys.argv[3])
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("0.0.0.0", port))
s.settimeout(1.0)
end = time.time() + seconds
open(path, "w").close()
while time.time() < end:
    try:
        data, _ = s.recvfrom(4096)
    except socket.timeout:
        continue
    with open(path, "a") as f:
        f.write(data.hex() + "\n")
