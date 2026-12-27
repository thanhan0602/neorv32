#!/usr/bin/env python3
"""One-session loopback GDB endpoint for the Space Invaders USER4 worker."""
import argparse
import contextlib
import queue
import re
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

XSDB = r'call D:\2026.1\Vitis\bin\xsdb.bat user4_debug.tcl'
WINDOWS_TEMP = Path('/mnt/c/Users/1/AppData/Local/Temp')
COMMAND_TIMEOUT = 20
CLEANUP_TIMEOUT = 30
GPIO_CALL = 0x758
REGS = 'zero ra sp gp tp t0 t1 t2 fp s1 a0 a1 a2 a3 a4 a5 a6 a7 s2 s3 s4 s5 s6 s7 s8 s9 s10 s11 t3 t4 t5 t6 pc'.split()
XML = ('<?xml version="1.0"?><!DOCTYPE target SYSTEM "gdb-target.dtd">'
       '<target><architecture>riscv:rv32</architecture>'
       '<feature name="org.gnu.gdb.riscv.cpu">' + ''.join(
           f'<reg name="{name}" bitsize="32" regnum="{i}" type="' +
           ('code_ptr' if i == 32 else 'data_ptr' if i == 2 else 'int') + '"/>'
           for i, name in enumerate(REGS)) + '</feature></target>').encode()


def log(message):
    print(message, file=sys.stderr, flush=True)


class WorkerError(RuntimeError):
    pass


class Worker:
    def __init__(self, directory):
        self.events = queue.Queue()
        shutil.copyfile(Path(__file__).with_name('user4_debug.tcl'), directory / 'user4_debug.tcl')
        self.proc = subprocess.Popen(
            ['cmd.exe', '/d', '/c', XSDB], cwd=directory,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, encoding='utf-8', errors='replace', bufsize=1,
            start_new_session=True)
        threading.Thread(target=self.read_output, daemon=True).start()

    def read_output(self):
        try:
            for line in self.proc.stdout:
                line = line.strip()
                if line.startswith('USER4 '):
                    kind, _, data = line[6:].partition(' ')
                    self.events.put((kind, data))
                elif line:
                    log('XSDB: ' + line)
        finally:
            self.events.put(('EOF', ''))

    def receive(self, deadline):
        try:
            return self.events.get(timeout=max(0, deadline - time.monotonic()))
        except queue.Empty as exc:
            raise WorkerError('Timed out waiting for XSDB') from exc

    def ready(self):
        kind, data = self.receive(time.monotonic() + COMMAND_TIMEOUT)
        if kind != 'READY':
            raise WorkerError(f'XSDB startup failed: {kind} {data}')

    def command(self, command):
        log('XSDB request: ' + command) if command.startswith(('add ', 'remove ')) else None
        self.proc.stdin.write(command + '\n')
        self.proc.stdin.flush()
        kind, data = self.receive(time.monotonic() + COMMAND_TIMEOUT)
        if kind == 'NO_SLOT':
            return None
        if kind != 'OK':
            raise WorkerError(f'XSDB {command}: {kind} {data}')
        return data

    def close(self, was_halted):
        deadline = time.monotonic() + CLEANUP_TIMEOUT
        with contextlib.suppress(OSError):
            self.proc.stdin.close()  # EOF takes the Tcl worker through finally.
        cleanup = None
        errors = []
        try:
            while True:
                kind, data = self.receive(deadline)
                if kind == 'CLOSED':
                    break
                if kind == 'EOF':
                    raise WorkerError('XSDB exited without CLOSED')
                if kind == 'CLEANUP':
                    cleanup = data
                elif kind in ('CLEANUP_ERROR', 'RELEASE_ERROR'):
                    errors.append(f'{kind}: {data}')
                elif kind == 'ERROR':
                    log('XSDB: ' + data)
            if self.proc.wait(timeout=max(0, deadline - time.monotonic())):
                errors.append('XSDB exit status was nonzero')
        except (WorkerError, subprocess.TimeoutExpired) as exc:
            raise WorkerError('Cleanup could not be confirmed; check the FPGA before reconnecting: ' + str(exc)) from exc
        running = re.fullmatch(r'resumed ([0-9a-fA-F]{8})', cleanup or '')
        verified = running and (int(running[1], 16) & 0x0f00) == 0x0c00
        if errors or (not verified and (was_halted or cleanup not in ('untouched', 'not-owned'))):
            raise WorkerError(f'Cleanup not confirmed: {cleanup or "no status"}; ' + '; '.join(errors))
        if verified:
            log(f'FPGA CPU running verified: DMSTATUS={running[1]}; XSDB closed')
        else:
            log(f'XSDB closed: {cleanup}')


class Remote:
    def __init__(self, conn, worker, run_limit, reset_on_attach=False):
        self.conn = conn
        self.worker = worker
        self.run_limit = run_limit
        self.reset_on_attach = reset_on_attach
        self.conn.settimeout(0.1)
        if self.conn.family == socket.AF_INET:
            self.conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.input = bytearray()
        self.reply = b''
        self.registers = None
        self.pc = None
        self.rom = {}
        self.deferred = set()
        self.breakpoints = set()
        self.touched = False
        self.closed = False

    def send(self, payload):
        wire = bytearray()
        for byte in payload:
            if byte in b'$#}*':
                wire.extend((125, byte ^ 32))
            else:
                wire.append(byte)
        self.reply = b'$' + wire + b'#' + f'{sum(wire) & 255:02x}'.encode()
        self.conn.sendall(self.reply)

    def receive(self):
        while self.input:
            first = self.input[0]
            if first == 3:
                del self.input[0]
                return b'\x03'
            if first != 36:
                del self.input[0]
                if first == 45 and self.reply:
                    self.conn.sendall(self.reply)
                continue
            end = self.input.find(b'#', 1)
            if end == -1 or len(self.input) < end + 3:
                break
            payload = bytes(self.input[1:end])
            checksum = bytes(self.input[end + 1:end + 3])
            del self.input[:end + 3]
            if checksum.lower() != f'{sum(payload) & 255:02x}'.encode():
                self.conn.sendall(b'-')
                continue
            self.conn.sendall(b'+')
            return payload
        if len(self.input) > 4096:
            raise WorkerError('Oversized GDB request')
        try:
            chunk = self.conn.recv(4096)
        except socket.timeout:
            return None
        if not chunk:
            raise EOFError
        self.input.extend(chunk)
        return None

    def stop(self, data, interrupt=False):
        if not re.fullmatch(r'[0-9a-fA-F]{8} [0-7]', data or ''):
            raise WorkerError(f'Invalid stop status: {data!r}')
        pc, cause = data.split()
        self.pc = int(pc, 16)
        self.registers = None
        reason = b''
        if cause == '2':
            log(f'Hardware trigger stop: DPC=0x{pc}, DCSR.cause=2')
            # This core can trigger after retirement. GDB may discard an
            # explicit hwbreak stop if DPC is not a breakpoint address.
            # Report a plain SIGTRAP in that case, without rewriting the PC
            # or pretending that the retired instruction has not executed.
            if int(pc, 16) in self.breakpoints:
                reason = b'hwbreak:;'
        return (b'T02' if interrupt else b'T05') + b'thread:1;' + reason + b'20:' + struct.pack('<I', int(pc, 16)).hex().encode() + b';'

    def reset_to_gpio(self):
        # Run startup before accepting GDB breakpoints. A user breakpoint on
        # line 289 resolves to main's prologue, not the call on that same line.
        initial = self.worker.command('reset_halt')
        log(f'FPGA system reset halted in startup: DPC/cause={initial}')
        trigger = GPIO_CALL - 2  # This core stops after retiring sw s4,8(sp).
        if self.worker.command(f'mem 0x{trigger:x} 0x4').lower() != '52c4e128':
            raise WorkerError('Unexpected main GPIO instructions; check the programmed game image')
        if self.worker.command(f'add 0x{trigger:x}') is None:
            raise WorkerError('No free startup trigger for main GPIO')
        self.worker.command('resume run')
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            state = self.worker.command('status')
            if state != 'running':
                self.worker.command(f'remove 0x{trigger:x}')
                if state != f'{GPIO_CALL:08x} 2':
                    raise WorkerError(f'Unexpected stop before main GPIO: {state!r}')
                log(f'Main GPIO ready at 0x{GPIO_CALL:x}; startup trigger released')
                return state
        # The worker cleanup halts before restoring any still-owned triggers.
        raise WorkerError('Timed out waiting for main GPIO')

    def read_chunk(self, addr, size):
        # Only IMEM is immutable on this board. Never reuse stack/data reads.
        key = (addr, size)
        if key in self.rom:
            return self.rom[key]
        data = self.worker.command(f'mem 0x{addr:x} 0x{size:x}')
        if not re.fullmatch(f'[0-9a-fA-F]{{{size * 2}}}', data or ''):
            raise WorkerError('Invalid memory reply')
        if addr + size <= 0x20000:
            if len(self.rom) >= 4096:
                self.rom.clear()
            self.rom[key] = data
        return data

    def next_pc(self):
        # GDB implements software single-step with a trigger at the next PC.
        # USER4 triggers retire that instruction too. Use DCSR.step instead
        # when the requested breakpoint is exactly one instruction away.
        pc = self.pc
        if pc is None or pc > 0x1fffc:
            return None
        data = self.read_chunk(pc, 4)
        word = int.from_bytes(bytes.fromhex(data), 'little')
        insn = word & 0xffff
        if insn in (0x8082, 0x9082) or word == 0x00008067:  # C.JR/C.JALR ra, RET
            target = struct.unpack('<I', bytes.fromhex(self.read_registers()[1].decode()))[0] & ~1
        elif insn & 0xe003 in (0x2001, 0xa001):  # RV32 C.JAL / C.J
            offset = (((insn >> 12) & 1) << 11 | ((insn >> 11) & 1) << 4 |
                      ((insn >> 9) & 3) << 8 | ((insn >> 8) & 1) << 10 |
                      ((insn >> 7) & 1) << 6 | ((insn >> 6) & 1) << 7 |
                      ((insn >> 3) & 7) << 1 | ((insn >> 2) & 1) << 5)
            target = pc + ((offset ^ 0x800) - 0x800)
        elif word & 0x7f == 0x6f:  # JAL
            offset = ((word >> 31) << 20 | (word & 0xff000) |
                      ((word >> 20) & 1) << 11 | ((word >> 21) & 0x3ff) << 1)
            target = pc + ((offset ^ 0x100000) - 0x100000)
        elif insn & 3 == 3:
            if word & 0x7f in (0x63, 0x67, 0x73):  # branch, indirect jump, system
                return None
            target = pc + 4
        else:
            if insn & 0xe003 in (0xc001, 0xe001) or insn & 0xe07f == 0x8002:
                return None  # compressed conditional branch or indirect jump
            target = pc + 2
        return target

    def resume(self, mode):
        step_target = None
        if self.reset_on_attach and mode == 'run' and self.breakpoints:
            target = self.next_pc()
            if target in self.breakpoints:
                step_target = target
        if step_target is not None:
            log(f'Single-stepping toward 0x{step_target:x}')
            mode = 'step'
        # A persistent breakpoint previously handled by DCSR.step must be
        # installed before a later free run. Never silently skip a breakpoint.
        if mode == 'run':
            for addr in tuple(self.deferred):
                if self.worker.command(f'add 0x{addr:x}') is None:
                    return b'E28'
                self.deferred.remove(addr)
        self.worker.command('resume ' + mode)
        deadline = time.monotonic() + self.run_limit
        # Check immediately for short steps and nearby breakpoints. Only wait
        # for debugger input when the hart is actually still running.
        while time.monotonic() < deadline:
            state = self.worker.command('status')
            if state != 'running':
                if step_target is not None and state != f'{step_target:08x} 4':
                    log(f'Step expected DPC=0x{step_target:x}, cause=4; actual: {state!r}')
                return self.stop(state)
            incoming = self.receive()
            if incoming == b'\x03':
                return self.stop(self.worker.command('halt'), interrupt=True)
            if incoming is not None:
                raise WorkerError('Unexpected packet while the hart is running')
        log('Run limit reached; halting the hart for the debugger')
        return self.stop(self.worker.command('halt'), interrupt=True)

    def read_registers(self):
        if self.registers is None:
            words = self.worker.command('registers').split()
            if len(words) != 33 or any(not re.fullmatch('[0-9a-fA-F]{8}', w) for w in words):
                raise WorkerError('Invalid register block')
            self.registers = [struct.pack('<I', int(w, 16)).hex().encode() for w in words]
        return self.registers

    def dispatch(self, packet):
        if packet.startswith(b'qSupported'):
            return b'PacketSize=400;qXfer:features:read+;hwbreak+;vContSupported+'
        if packet.startswith(b'qXfer:features:read:target.xml:'):
            match = re.fullmatch(rb'qXfer:features:read:target.xml:([0-9a-fA-F]+),([0-9a-fA-F]+)', packet)
            if not match:
                return b'E01'
            offset, length = (int(value, 16) for value in match.groups())
            end = offset + min(length, 0x3ff)
            return (b'l' if end >= len(XML) else b'm') + XML[offset:end]
        if packet == b'qAttached':
            return b'1'
        if packet in (b'Hg0', b'Hg1', b'Hg-1', b'Hc0', b'Hc1', b'Hc-1', b'T1', b'!'):
            return b'OK'
        if packet == b'qC':
            return b'QC1'
        if packet == b'qfThreadInfo':
            return b'm1'
        if packet == b'qsThreadInfo':
            return b'l'
        if packet == b'g':
            return b''.join(self.read_registers())
        if re.fullmatch(rb'p[0-9a-fA-F]{1,8}', packet):
            reg = int(packet[1:], 16)
            return self.read_registers()[reg] if reg < 33 else b'E01'
        match = re.fullmatch(rb'm([0-9a-fA-F]{1,8}),([0-9a-fA-F]{1,8})', packet)
        if match:
            addr, count = (int(value, 16) for value in match.groups())
            if not count:
                return b''
            end = addr + count
            if count > 512 or not (end <= 0x20000 or 0x80000000 <= addr < end <= 0x80008000):
                return b'E14'
            chunks = []
            while addr < end:
                size = min(128, end - addr)
                data = self.read_chunk(addr, size)
                chunks.append(data.encode())
                addr += size
            return b''.join(chunks)
        match = re.fullmatch(rb'([Zz])1,([0-9a-fA-F]{1,8}),[0-9a-fA-F]+', packet)
        if match:
            op, value = match.groups()
            addr = int(value, 16)
            if addr >= 0x20000 or addr & 1:
                return b'E22'
            if op == b'Z':
                if addr not in self.breakpoints:
                    if self.reset_on_attach and addr == self.next_pc():
                        self.deferred.add(addr)
                    elif self.worker.command(f'add 0x{addr:x}') is None:
                        return b'E28'
                    self.breakpoints.add(addr)
            elif addr in self.breakpoints:
                if addr in self.deferred:
                    self.deferred.remove(addr)
                else:
                    self.worker.command(f'remove 0x{addr:x}')
                self.breakpoints.remove(addr)
            return b'OK'
        if packet == b'vCont?':
            return b'vCont;c;s'
        if packet in (b'c', b'vCont;c', b'vCont;c:1', b'vCont;c:-1'):
            result = self.resume('run')
            if not result.startswith(b'E'):
                self.last_stop = result
            return result
        if packet in (b's', b'vCont;s', b'vCont;s:1', b'vCont;s:-1'):
            self.last_stop = self.resume('step')
            return self.last_stop
        if packet == b'?':
            return self.last_stop
        if packet == b'\x03':
            self.last_stop = self.stop(self.worker.command('halt'), interrupt=True)
            return self.last_stop
        if packet in (b'D', b'D;1', b'k', b'vKill;1'):
            self.close()
            return b'OK'
        if packet.startswith((b'Z0', b'z0', b'M', b'X', b'G', b'P', b'R', b'vRun', b'vFlash', b'qRcmd')):
            return b'E01'
        return b''

    def close(self):
        if not self.closed:
            self.closed = True
            self.worker.close(self.touched)

    def serve(self):
        try:
            self.worker.ready()
            self.touched = True
            if self.reset_on_attach:
                initial = self.reset_to_gpio()
            else:
                initial = self.worker.command('halt')
            self.last_stop = self.stop(initial)
            while not self.closed:
                packet = self.receive()
                if packet is not None:
                    self.send(self.dispatch(packet))
        except (EOFError, ConnectionError):
            log('GDB disconnected; restoring target state')
        finally:
            self.close()


def interrupted(signum, frame):
    raise KeyboardInterrupt


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--port', type=int, default=3333)
    parser.add_argument('--run-limit', type=float, default=120.0,
                        help='Seconds before an uninterrupted run is stopped (default 120)')
    parser.add_argument('--reset-on-attach', action='store_true',
                        help='Reset the NEORV32 system and halt at startup on connection; does not load firmware')
    args = parser.parse_args()
    if not 1 <= args.port <= 65535 or not 1 <= args.run_limit <= 3600:
        parser.error('port must be 1..65535 and run limit 1..3600 seconds')
    signal.signal(signal.SIGTERM, interrupted)
    stage = None
    try:
        with socket.socket() as listener:
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            listener.bind(('127.0.0.1', args.port))
            listener.listen(1)
            mode = 'reset on attach; no load' if args.reset_on_attach else 'no reset/load'
            log(f'USER4 GDB listening on 127.0.0.1:{args.port} (one session; {mode})')
            conn, _ = listener.accept()
            with conn:
                stage = Path(tempfile.mkdtemp(prefix='space-invaders-user4.', dir=WINDOWS_TEMP))
                Remote(conn, Worker(stage), args.run_limit, args.reset_on_attach).serve()
    except KeyboardInterrupt:
        return 130
    except (OSError, WorkerError) as exc:
        log(str(exc))
        return 1
    finally:
        if stage is not None:
            try:
                (stage / 'user4_debug.tcl').unlink(missing_ok=True)
                stage.rmdir()
            except OSError as exc:
                log(f'Could not remove staging directory {stage}: {exc}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
