"""Validate three UART captures and print median cycles per 512-iteration kernel."""
import re
import statistics
import sys
from pathlib import Path

names = ('shift01', 'shift04', 'shift16', 'shift31', 'multiply')
modes = ('base', 'shift4', 'dsp')
results = {}
reference = {}
for mode in modes:
    frames = []
    frame = None
    raw = (Path(sys.argv[1]) / mode / 'uart.txt').read_bytes()
    encoding = 'utf-16' if raw.startswith((bytes.fromhex('fffe'), bytes.fromhex('feff'))) else 'utf-8-sig'
    for line in raw.decode(encoding).splitlines():
        if line == 'ALU_BEGIN':
            frame = {}
        elif line == 'ALU_PASS' and frame is not None:
            if set(frame) != set(names):
                sys.exit(f'{mode}: missing measurements')
            frames.append(frame)
            frame = None
        elif frame is not None and line:
            match = re.fullmatch(r'(\w+) cycles=(\d+) inst=(\d+) sum=([0-9a-fA-F]+) PASS', line)
            if not match or match[1] in frame:
                sys.exit(f'{mode}: unexpected UART output {line!r}')
            name, cycles, inst, checksum = match.groups()
            if reference.setdefault(name, (inst, checksum)) != (inst, checksum):
                sys.exit(f'{mode}: mismatch for {name}')
            frame[name] = int(cycles)
    if len(frames) < 3:
        sys.exit(f'{mode}: expected three complete frames')
    results[mode] = {name: int(statistics.median(f[name] for f in frames)) for name in names}
print('kernel,base,shift4,dsp,speedup_base_to_dsp')
for name in names:
    counts = [results[mode][name] for mode in modes]
    print(name, *counts, f'{counts[0]/counts[-1]:.2f}', sep=',')
