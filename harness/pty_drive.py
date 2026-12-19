#!/usr/bin/env python3
"""Treibt einen Befehl in einem echten PTY und beantwortet Prompts.

Usage: pty_drive.py <answers-file> -- <cmd> [args...]

Jede Zeile aus <answers-file> wird gesendet, sobald die letzte Ausgabezeile
mit ": " endet (unsere ask_value/ask_yes_no-Prompts). Nur stdlib, damit der
Mock-Harness ohne Zusatzpakete interaktive Läufe testen kann.
"""

import errno
import os
import pty
import select
import sys
import time


def main() -> int:
    if len(sys.argv) < 4 or sys.argv[2] != "--":
        print("usage: pty_drive.py <answers-file> -- <cmd> [args...]", file=sys.stderr)
        return 2
    answers = open(sys.argv[1], encoding="utf-8").read().splitlines()
    cmd = sys.argv[3:]
    timeout = float(os.environ.get("PTY_TIMEOUT", "120"))

    pid, fd = pty.fork()
    if pid == 0:
        os.environ["TERM"] = "dumb"
        os.execvp(cmd[0], cmd)

    out = bytearray()
    idx = 0
    armed = True
    status = None
    deadline = time.monotonic() + timeout

    def drain() -> bool:
        """Liest verfügbare PTY-Daten; True bei EOF/Fehler."""
        nonlocal armed, idx
        try:
            chunk = os.read(fd, 4096)
        except OSError as exc:
            if exc.errno == errno.EIO:
                return True
            raise
        if not chunk:
            return True
        out.extend(chunk)
        os.write(1, chunk)
        if b"\n" in chunk or b"\r" in chunk:
            armed = True
        last = bytes(out[-256:]).split(b"\n")[-1].replace(b"\r", b"")
        if armed and last.endswith(b": ") and idx < len(answers):
            os.write(fd, (answers[idx] + "\n").encode())
            idx += 1
            armed = False
        return False

    while status is None:
        if time.monotonic() > deadline:
            print("\nPTY timeout", file=sys.stderr)
            try:
                os.kill(pid, 9)
            except OSError:
                pass
            os.waitpid(pid, 0)
            return 124
        ready, _, _ = select.select([fd], [], [], 0.1)
        if ready and drain():
            _, status = os.waitpid(pid, 0)
            break
        wpid, st = os.waitpid(pid, os.WNOHANG)
        if wpid == pid:
            # Restliche Ausgabe abholen (falls vorhanden)
            while True:
                ready, _, _ = select.select([fd], [], [], 0.05)
                if not ready or drain():
                    break
            status = st
        elif ready:
            # Kind lebt noch, aber drain() lieferte Daten: weiter warten
            continue

    try:
        os.close(fd)
    except OSError:
        pass
    return os.waitstatus_to_exitcode(status)


if __name__ == "__main__":
    sys.exit(main())
