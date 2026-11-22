"""Cause real swap thrashing on purpose, for recording a fixture and checking Roche's memory alerts.

The hog fills memory with random (incompressible) data in chunks until macOS starts swapping, takes
`--overshoot` more, then keeps touching every page for `--hold` minutes so pages keep moving in and out of
swap. Then it lets go and exits. Ctrl-C lets go at once.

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
PAGE = os.sysconf("SC_PAGE_SIZE") if hasattr(os, "sysconf") else 16384
DATA_VOLUME = "/System/Volumes/Data" if os.path.isdir("/System/Volumes/Data") else "/"

_SWAP_USED = re.compile(r"used\s*=\s*([\d.]+)([KMGT])")
_UNITS = {"K": 1024, "M": MB, "G": GB, "T": 1024 * GB}


def parse_swap_used(text: str) -> int:
    """Bytes of swap in use, from `sysctl vm.swapusage` output."""
    match = _SWAP_USED.search(text)
    if not match:
        raise ValueError(f"unexpected vm.swapusage output: {text!r}")
    return int(float(match.group(1)) * _UNITS[match.group(2)])


class Step(Enum):
    GROW = "grow"
    HOLD = "hold"
    RELEASE = "release"


@dataclass(frozen=True)
class Limits:
    overshoot: int
    maximum: int
    min_free: int


@dataclass(frozen=True)
class Reading:
    allocated: int
    swap_used: int
    free_disk: int


def next_step(
    limits: Limits, swap_at_start: int, swapping_since: int | None, now: Reading
) -> Step:
    """What to do next. `swapping_since` is how much was allocated when swap first grew, or None if it hasn't."""
    if now.free_disk < limits.min_free // 2:
        return Step.RELEASE
    if now.allocated >= limits.maximum or now.free_disk < limits.min_free:
        return Step.HOLD
    if (
        swapping_since is not None
        and now.allocated >= swapping_since + limits.overshoot
    ):
        return Step.HOLD
    return Step.GROW


def started_swapping(swap_at_start: int, swap_used: int) -> bool:
    """Swap counts as started once it has grown by more than 256 MB since the hog began."""
    return swap_used - swap_at_start > CHUNK


def swap_used() -> int:
    output = subprocess.run(
        ["/usr/sbin/sysctl", "-n", "vm.swapusage"],
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    return parse_swap_used(output)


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


def touch(chunks: list[bytearray]) -> None:
    """Write one byte in every page, so each page has to be in memory."""
    for chunk in chunks:
        view = memoryview(chunk)
        for offset in range(0, len(chunk), PAGE):
            view[offset] ^= 1


def log(message: str) -> None:
    print(f"[{time.strftime('%H:%M:%S')}] {message}", flush=True)


def run(limits: Limits, hold: float) -> int:
    pattern = os.urandom(16 * MB)
    chunks: list[bytearray] = []
    swap_at_start = swap_used()
    swapping_since: int | None = None
    log(
        f"Swap in use: {swap_at_start / GB:.1f} GB, free disk: {free_disk() / GB:.1f} GB. "
        f"Growing until macOS swaps, then {limits.overshoot / GB:g} GB more (at most {limits.maximum / GB:g} GB)."
    )
    try:
        while True:
            reading = Reading(len(chunks) * CHUNK, swap_used(), free_disk())
            if swapping_since is None and started_swapping(
                swap_at_start, reading.swap_used
            ):
                swapping_since = reading.allocated
                log(f"macOS started swapping at {reading.allocated / GB:.1f} GB held.")
            step = next_step(limits, swap_at_start, swapping_since, reading)
            if step is Step.RELEASE:
                log(
                    f"Free disk fell to {reading.free_disk / GB:.1f} GB. Letting go early."
                )
                return 1
            if step is Step.HOLD:
                break
            chunk = bytearray(CHUNK)
            for offset in range(0, CHUNK, len(pattern)):
                chunk[offset : offset + len(pattern)] = pattern
            chunks.append(chunk)
            if len(chunks) % 4 == 0:
                log(
                    f"Holding {len(chunks) * CHUNK / GB:.1f} GB, swap {reading.swap_used / GB:.1f} GB."
                )

        log(
            f"Holding {len(chunks) * CHUNK / GB:.1f} GB for {hold:g} minutes, touching every page."
        )
        deadline = time.monotonic() + hold * 60
        sweeps = 0
        next_report = time.monotonic() + 15
        while time.monotonic() < deadline:
            touch(chunks)
            sweeps += 1
            if free_disk() < limits.min_free // 2:
                log("Free disk is low. Letting go early.")
                return 1
            if time.monotonic() >= next_report:
                next_report += 15
                log(f"{sweeps} sweeps, swap {swap_used() / GB:.1f} GB.")
        log("Done. Letting go.")
        return 0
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
        "--overshoot",
        type=float,
        default=2,
        help="GB to take after swapping starts (default 2)",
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
    args = parser.parse_args(argv)

    limits = Limits(
        overshoot=int(args.overshoot * GB),
        maximum=int(args.max * GB) if args.max else physical_memory(),
        min_free=int(args.min_free * GB),
    )
    if free_disk() < limits.min_free:
        print(
            f"Only {free_disk() / GB:.1f} GB of disk is free, under the {args.min_free:g} GB the hog keeps free for swap.",
            file=sys.stderr,
        )
        return 1
    return run(limits, args.hold)


if __name__ == "__main__":
    sys.exit(main())
