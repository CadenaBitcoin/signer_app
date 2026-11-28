#!/usr/bin/env python3
"""Run a command on a pseudo-terminal and answer its prompts, for tool/test_apple_credentials.sh only.

    pty_drive.py [--send LINE]... [--signal NAME --signal-after SECONDS [--signal-on TEXT]] [--timeout SECONDS] -- COMMAND [ARG...]

A prompt is output that ends in "> ". Each --send line answers the next prompt. After the last line was sent (or, with --signal-on, once TEXT has appeared in the
output), --signal NAME is delivered to the command after --signal-after seconds. The terminal transcript (what a person would have seen, including echo) goes to stdout; the exit status is
the command's. Terminal echo is the terminal's own: a value typed at a hidden prompt must not appear in the transcript.
"""
import os
import pty
import select
import signal
import sys
import time


def main():
    argv = sys.argv[1:]
    sends, sig, after, timeout, on_text = [], None, 0.0, 120.0, None
    while argv and argv[0] != "--":
        flag, value = argv[0], argv[1]
        argv = argv[2:]
        if flag == "--send":
            sends.append(value)
        elif flag == "--signal":
            sig = getattr(signal, "SIG" + value)
        elif flag == "--signal-after":
            after = float(value)
        elif flag == "--signal-on":
            on_text = value.encode()
        elif flag == "--timeout":
            timeout = float(value)
    cmd = argv[1:]
    pid, fd = pty.fork()
    if pid == 0:
        os.execvp(cmd[0], cmd)
    transcript, chunk, sent, deadline, signal_at = b"", b"", 0, time.time() + timeout, None
    status = None
    if sig and not sends and not on_text:
        signal_at = time.time() + after
    while True:
        if time.time() > deadline:
            os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)
            sys.stdout.write(transcript.decode("utf-8", "replace") + "\n[pty_drive: TIMEOUT]\n")
            sys.exit(124)
        if signal_at and time.time() >= signal_at:
            os.kill(pid, sig)
            signal_at = None
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            try:
                data = os.read(fd, 4096)
            except OSError:
                data = b""
            if not data:
                break
            transcript += data
            chunk += data
            if on_text and sig and signal_at is None and on_text in transcript:
                signal_at = time.time() + after
            if chunk.endswith(b"> ") and sent < len(sends):
                os.write(fd, (sends[sent] + "\n").encode())
                sent += 1
                chunk = b""
                if sent == len(sends) and sig and not on_text:
                    signal_at = time.time() + after
    _, status = os.waitpid(pid, 0)
    sys.stdout.write(transcript.decode("utf-8", "replace"))
    sys.exit(os.waitstatus_to_exitcode(status))


if __name__ == "__main__":
    main()
