"""Cause real swap thrashing on purpose, for recording a fixture and checking Roche's memory alerts.

The hog holds random (incompressible) data and touches every page of it, over and over. While memory isn't
short, macOS just pushes idle pages of other apps out and the hog runs at memory speed: no thrashing. So the
hog keeps growing until swap traffic during its sweeps stays above `--target` MB/s, which means its own pages
are being swapped out and back in. From then it holds for `--hold` minutes, growing again if traffic falls
off, then lets go and exits. Ctrl-C lets go at once.

Swap files live on the disk, so the hog never grows while free disk space is under `--min-free`, and lets go
early if it falls under half of that.
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass
from enum import Enum

GB = 1024**3
MB = 1024**2
CHUNK = 256 * MB
PAGE = os.sysconf("SC_PAGE_SIZE")
DATA_VOLUME = "/System/Volumes/Data" if os.path.isdir("/System/Volumes/Data") else "/"

_PAGE_SIZE = re.compile(r"page size of (\d+) bytes")
_COUNTER = re.compile(r"^(Swapins|Swapouts):\s+(\d+)\.?$", re.MULTILINE)


def parse_swap_bytes(text: str) -> int:
    """Bytes swapped in plus swapped out since boot, from `vm_stat` output."""
    page = _PAGE_SIZE.search(text)
    counters = dict(_COUNTER.findall(text))
    if not page or set(counters) != {"Swapins", "Swapouts"}:
        raise ValueError(f"unexpected vm_stat output: {text[:200]!r}")
    return (int(counters["Swapins"]) + int(counters["Swapouts"])) * int(page.group(1))


class Step(Enum):
    GROW = "grow"
    KEEP = "keep"
    RELEASE = "release"


@dataclass(frozen=True)
class Limits:
    target: float
    """Bytes per second of swap traffic that counts as thrashing."""
    maximum: int
    min_free: int


@dataclass(frozen=True)
class Reading:
    allocated: int
    swap_rate: float
    free_disk: int


def next_step(limits: Limits, now: Reading) -> Step:
    """Grow while swap traffic is under the target and there's room to; let go if the disk gets very low."""
    if now.free_disk < limits.min_free // 2:
        return Step.RELEASE
    if now.swap_rate >= limits.target:
        return Step.KEEP
    if now.allocated + CHUNK > limits.maximum or now.free_disk < limits.min_free:
        return Step.KEEP
    return Step.GROW


def swapped_bytes() -> int:
    output = subprocess.run(
        ["/usr/bin/vm_stat"], capture_output=True, text=True, check=True
    ).stdout
    return parse_swap_bytes(output)


def free_disk() -> int:
    return shutil.disk_usage(DATA_VOLUME).free


def physical_memory() -> int:
    output = subprocess.run(
        ["/usr/sbin/sysctl", "-n", "hw.memsize"],
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    return int(output.strip())


def new_chunk(pattern: bytes) -> bytearray:
    chunk = bytearray(CHUNK)
    for offset in range(0, CHUNK, len(pattern)):
        chunk[offset : offset + len(pattern)] = pattern
    return chunk


def touch(chunks: list[bytearray]) -> None:
    """Write one byte in every page, so each page has to be in memory."""
    for chunk in chunks:
        view = memoryview(chunk)
        for offset in range(0, len(chunk), PAGE):
            view[offset] ^= 1


def log(message: str) -> None:
    print(f"[{time.strftime('%H:%M:%S')}] {message}", flush=True)


def run(limits: Limits, hold: float, give_up: float) -> int:
    pattern = os.urandom(16 * MB)
    chunks: list[bytearray] = []
    started = time.monotonic()
    thrashing_since: float | None = None
    next_report = started
    log(
        f"Free disk: {free_disk() / GB:.1f} GB. Growing until swap traffic stays above "
        f"{limits.target / MB:g} MB/s (at most {limits.maximum / GB:g} GB), then holding for {hold:g} minutes."
    )
    try:
        while True:
            before, began = swapped_bytes(), time.monotonic()
            touch(chunks)
            elapsed = max(time.monotonic() - began, 0.001)
            rate = (swapped_bytes() - before) / elapsed
            now = time.monotonic()
            reading = Reading(len(chunks) * CHUNK, rate, free_disk())

            step = next_step(limits, reading)
            if step is Step.RELEASE:
                log(
                    f"Free disk fell to {reading.free_disk / GB:.1f} GB. Letting go early."
                )
                return 1
            if rate >= limits.target and thrashing_since is None:
                thrashing_since = now
                log(
                    f"Thrashing at {reading.allocated / GB:.2f} GB held ({rate / MB:.0f} MB/s of swap)."
                )
            if step is Step.GROW:
                # Still growing means traffic fell under the target: an early burst from macOS paging out other
                # apps doesn't count towards the hold.
                thrashing_since = None
                chunks.append(new_chunk(pattern))

            if now >= next_report:
                next_report = now + 15
                log(
                    f"Holding {reading.allocated / GB:.2f} GB, swap traffic {rate / MB:.0f} MB/s."
                )
            if thrashing_since is not None and now - thrashing_since >= hold * 60:
                log("Done. Letting go.")
                return 0
            if thrashing_since is None and now - started >= give_up * 60:
                log(
                    f"No thrashing after {give_up:g} minutes at {reading.allocated / GB:.2f} GB. "
                    "Raise --max to hold more. Letting go."
                )
                return 2
    except KeyboardInterrupt:
        log("Stopped. Letting go.")
        return 130
    finally:
        chunks.clear()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument(
        "--target",
        type=float,
        default=100,
        help="MB/s of swap traffic to hold (default 100)",
    )
    parser.add_argument(
        "--hold", type=float, default=5, help="minutes to keep thrashing (default 5)"
    )
    parser.add_argument(
        "--max",
        type=float,
        default=None,
        help="GB to hold at most (default: physical memory)",
    )
    parser.add_argument(
        "--min-free", type=float, default=8, help="GB of free disk to keep (default 8)"
    )
    parser.add_argument(
        "--give-up",
        type=float,
        default=10,
        help="minutes to try before giving up (default 10)",
    )
    args = parser.parse_args(argv)

    limits = Limits(
        target=args.target * MB,
        maximum=int(args.max * GB) if args.max else physical_memory(),
        min_free=int(args.min_free * GB),
    )
    if free_disk() < limits.min_free:
        print(
            f"Only {free_disk() / GB:.1f} GB of disk is free, under the {args.min_free:g} GB the hog keeps free for swap.",
            file=sys.stderr,
        )
        return 1
    return run(limits, args.hold, args.give_up)


if __name__ == "__main__":
    sys.exit(main())
