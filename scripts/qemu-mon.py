# Drive the test VM of scripts/qemu-test-esp.sh through its QEMU monitor socket.
#   python3 -I scripts/qemu-mon.py ~/multiboot-build/qemu/mon.sock STEP...
# STEP: "sleep N" | "shot NAME" (PNG into <sock dir>/shots/NAME.png, needs python3-pil) | "type TEXT" (types TEXT,
# then Enter) | anything else is sent to the monitor as is (e.g. "sendkey down", "sendkey ret", "system_reset", "quit").
import os, socket, sys, time
from PIL import Image

KEYS = {'/': 'slash', ' ': 'spc', '-': 'minus', '.': 'dot', '_': 'shift-minus', '(': 'shift-9', ')': 'shift-0',
        ',': 'comma', '=': 'equal', ':': 'shift-semicolon'}
sock = sys.argv[1]
shots = os.path.join(os.path.dirname(sock), 'shots')
os.makedirs(shots, exist_ok=True)
s = socket.socket(socket.AF_UNIX)
s.connect(sock)
time.sleep(0.3)
s.recv(65536)


def send(cmd, wait=0.3):
    s.send((cmd + '\n').encode())
    time.sleep(wait)


for step in sys.argv[2:]:
    if step.startswith('sleep '):
        time.sleep(float(step.split()[1]))
    elif step.startswith('shot '):
        p = os.path.join(shots, step.split()[1])
        send(f'screendump {p}.ppm', 1.5)
        Image.open(p + '.ppm').save(p + '.png')
        os.remove(p + '.ppm')
        print(p + '.png')
    elif step.startswith('type '):
        for ch in step[5:]:
            k = KEYS.get(ch) or (f'shift-{ch.lower()}' if ch.isupper() else ch)
            send(f'sendkey {k}', 0.05)
        send('sendkey ret', 1.5)
    else:
        send(step)
