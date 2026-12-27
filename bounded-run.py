#!/usr/bin/env python3
"""Run a command with a strict stdout byte cap and wall-clock timeout.

Output is buffered only up to `--max-bytes` and emitted to stdout only when the
child exits cleanly with status 0. If the child exceeds the byte limit, times
out, or exits non-zero, its process group is terminated and nothing is written
to stdout.
"""

import argparse
import os
import select
import signal
import subprocess
import sys
import time

EXIT_OVERFLOW = 75
EXIT_TIMEOUT = 124
EXIT_NOT_FOUND = 127


def kill_group(proc: subprocess.Popen) -> None:
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    except OSError:
        try:
            proc.kill()
        except OSError:
            pass
    try:
        proc.wait(timeout=2)
    except subprocess.TimeoutExpired:
        pass


def parse_args(argv: list[str]) -> tuple[int, float, list[str]]:
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--max-bytes", type=int, required=True)
    parser.add_argument("--timeout", type=float, required=True)
    if "--" not in argv:
        raise ValueError("missing `--` before command")
    sep = argv.index("--")
    opts = parser.parse_args(argv[:sep])
    cmd = argv[sep + 1 :]
    if opts.max_bytes <= 0:
        raise ValueError("--max-bytes must be positive")
    if opts.timeout <= 0:
        raise ValueError("--timeout must be positive")
    if not cmd:
        raise ValueError("missing command")
    return opts.max_bytes, opts.timeout, cmd


def main(argv: list[str]) -> int:
    try:
        max_bytes, timeout, cmd = parse_args(argv[1:])
    except (SystemExit, ValueError) as exc:
        sys.stderr.write(f"bounded-run: {exc}\n")
        return 2

    try:
        proc = subprocess.Popen(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            start_new_session=True,
        )
    except FileNotFoundError:
        return EXIT_NOT_FOUND
    except OSError as exc:
        sys.stderr.write(f"bounded-run: {exc}\n")
        return 126

    assert proc.stdout is not None
    fd = proc.stdout.fileno()
    os.set_blocking(fd, False)
    deadline = time.monotonic() + timeout
    chunks: list[bytes] = []
    total = 0

    try:
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                kill_group(proc)
                sys.stderr.write("bounded-run: command timed out\n")
                return EXIT_TIMEOUT

            ready, _, _ = select.select([fd], [], [], remaining)
            if not ready:
                kill_group(proc)
                sys.stderr.write("bounded-run: command timed out\n")
                return EXIT_TIMEOUT

            try:
                chunk = os.read(fd, min(8192, max_bytes - total + 1))
            except BlockingIOError:
                continue

            if not chunk:
                break

            total += len(chunk)
            if total > max_bytes:
                kill_group(proc)
                sys.stderr.write(
                    f"bounded-run: stdout exceeded {max_bytes} byte limit\n"
                )
                return EXIT_OVERFLOW

            chunks.append(chunk)
    finally:
        try:
            proc.stdout.close()
        except OSError:
            pass

    remaining = max(0.0, deadline - time.monotonic())
    try:
        returncode = proc.wait(timeout=remaining)
    except subprocess.TimeoutExpired:
        kill_group(proc)
        sys.stderr.write("bounded-run: command timed out\n")
        return EXIT_TIMEOUT

    if returncode != 0:
        return returncode if returncode > 0 else 128 - returncode

    sys.stdout.buffer.write(b"".join(chunks))
    sys.stdout.buffer.flush()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
