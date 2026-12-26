"""Generate the synthetic detector fixtures in Tests/RocheCoreTests/Fixtures.

Real recordings come from `rochectl record`. The cases here are hard or unpleasant to
produce on demand (a disk filling, a flapping pressure signal), so they are generated
deterministically. Run `just fixtures` after changing this file and commit the output.
"""

from __future__ import annotations

import argparse
import json
import random
from collections.abc import Iterator
from pathlib import Path
from typing import Any

REPO = Path(__file__).resolve().parent.parent
FIXTURES = REPO / "Tests" / "RocheCoreTests" / "Fixtures"

MB = 1024 * 1024
GIB = 1024 * MB
GB = 1_000_000_000
T0 = 1_800_000_000.0
HOME = "/Users/test"

Record = dict[str, Any]


def memory(t: float, pressure: int, swap: float, rng: random.Random) -> Record:
    """A memory sample with swap traffic split between ins and outs."""
    swap_in = swap * rng.uniform(0.4, 0.6)
    return {
        "kind": "memory",
        "time": t,
        "pressure": pressure,
        "swapInRate": round(swap_in, 1),
        "swapOutRate": round(swap - swap_in, 1),
        "compressionRate": round(swap * 2, 1),
        "decompressionRate": round(swap * 3, 1),
        "pageInRate": 100_000.0,
        "compressorBytes": 4 * GIB,
        "swapUsedBytes": 6 * GIB,
        "physicalBytes": 16 * GIB,
    }


def group(name: str, footprint: float, bundle: bool = True, pid: int = 100) -> Record:
    path = f"/Applications/{name}.app"
    return {
        "key": path if bundle else name,
        "name": name,
        "bundlePath": path if bundle else None,
        "footprintBytes": int(footprint),
        "processCount": 4,
        "largestPID": pid,
    }


def apps(t: float, groups: list[Record]) -> Record:
    ordered = sorted(groups, key=lambda g: -int(g["footprintBytes"]))
    return {"kind": "apps", "time": t, "groups": ordered, "skippedProcesses": 150}


def disk(t: float, available: float, total: int, purgeable: float = 2 * GB) -> Record:
    return {
        "kind": "disk",
        "time": t,
        "availableBytes": int(available),
        "importantAvailableBytes": int(available + purgeable),
        "totalBytes": total,
    }


def bucket(t: float, path: str, size: float, status: int = 0) -> Record:
    return {
        "kind": "bucket",
        "time": t,
        "path": path,
        "bytes": int(size),
        "status": status,
    }


def thrashing_synthetic() -> Iterator[Record]:
    """Five calm minutes, six minutes of heavy swapping while Chrome grows, then recovery."""
    rng = random.Random(1)
    chrome = 5 * GIB
    for step in range(0, 20 * 60, 5):
        t = T0 + step
        minute = step / 60
        if minute < 5:
            pressure, swap = 1, rng.uniform(0, 2 * MB)
        elif minute < 11:
            pressure = 4 if 7 <= minute < 9 else 2
            swap = rng.uniform(50 * MB, 110 * MB)
            chrome += 40 * MB
        else:
            pressure, swap = 1, rng.uniform(0, 1 * MB)
        yield memory(t, pressure, swap, rng)
        if step % (10 if pressure >= 2 else 60) == 0:
            yield apps(
                t,
                [
                    group("Google Chrome", chrome, pid=200),
                    group("Xcode", 6.2 * GIB, pid=300),
                    group("Slack", 1.8 * GIB, pid=400),
                    group("node", 900 * MB, bundle=False, pid=500),
                ],
            )


def thrashing_restarts() -> Iterator[Record]:
    """Swapping that stops long enough to end an episode and then starts again, so each burst is its own episode.
    Bursts at 1, 8 and 15 minutes with Floorp on top, the last lasting six minutes, then one at 25 minutes where rustc
    has taken over."""
    rng = random.Random(6)
    bursts = [(1, 3), (8, 10), (15, 21), (25, 27)]
    for step in range(0, 32 * 60, 5):
        t = T0 + step
        minute = step / 60
        heavy = any(start <= minute < end for start, end in bursts)
        pressure = 2 if heavy else 1
        swap = rng.uniform(50 * MB, 80 * MB) if heavy else rng.uniform(0, 1 * MB)
        if step % 10 == 0:
            rustc = 14 * GIB if minute >= 24 else 1 * GIB
            yield apps(
                t,
                [
                    group("Floorp", 12 * GIB, pid=20),
                    group("rustc", rustc, bundle=False, pid=21),
                ],
            )
        yield memory(t, pressure, swap, rng)


def flapping_pressure() -> Iterator[Record]:
    """Ten minutes of short swap bursts that must not count as thrashing, then an episode whose pressure and
    swap traffic flap every 30 seconds for twenty minutes, then a calm stretch long enough to end it."""
    rng = random.Random(2)
    for step in range(0, 40 * 60, 5):
        t = T0 + step
        minute = step / 60
        if minute < 10:
            burst = step % 60 < 10
            pressure = 2 if burst else 1
            swap = rng.uniform(60 * MB, 90 * MB) if burst else rng.uniform(0, 1 * MB)
        elif minute < 12:
            pressure, swap = 2, rng.uniform(50 * MB, 80 * MB)
        elif minute < 32:
            high = (step // 30) % 2 == 0
            pressure = 2 if high else 1
            swap = rng.uniform(50 * MB, 80 * MB) if high else rng.uniform(0, 1 * MB)
        else:
            pressure, swap = 1, rng.uniform(0, 1 * MB)
        yield memory(t, pressure, swap, rng)
        if step % 60 == 0:
            yield apps(
                t, [group("Safari", 8 * GIB, pid=10), group("Mail", 1 * GIB, pid=11)]
            )


def disk_slow_fill() -> Iterator[Record]:
    """A 500 GB disk losing 20 GB an hour, mostly to CoreSimulator and Downloads."""
    rng = random.Random(3)
    total = 500 * GB
    sim, downloads, caches = 30 * GB, 12 * GB, 8 * GB
    for minute in range(0, 3 * 60):
        t = T0 + minute * 60
        hours = minute / 60
        free = 60 * GB - 20 * GB * hours + rng.uniform(-30, 30) * 1_000_000
        yield disk(t, free, total)
        if minute % 5 == 0:
            yield bucket(
                t, f"{HOME}/Library/Developer/CoreSimulator", sim + 14 * GB * hours
            )
            yield bucket(t, f"{HOME}/Downloads", downloads + 5 * GB * hours)
            yield bucket(t, f"{HOME}/Library/Caches", caches + 0.2 * GB * hours)


def disk_download_spike() -> Iterator[Record]:
    """A 1 TB disk holding steady for an hour, then a download writing 400 MB/s for eight minutes."""
    rng = random.Random(4)
    total = 1000 * GB
    free = 300 * GB
    for minute in range(0, 80):
        t = T0 + minute * 60
        if 60 <= minute < 68:
            free -= 400_000_000 * 60
        yield disk(t, free + rng.uniform(-50, 50) * 1_000_000, total)
        if minute % 5 == 0 or minute in (61, 63, 65, 67):
            downloaded = max(0, min(minute, 68) - 60) * 24 * GB
            yield bucket(t, f"{HOME}/Downloads", 10 * GB + downloaded)


def disk_deletion_during_fill() -> Iterator[Record]:
    """A 500 GB disk falling 10 GB an hour for three hours, with a 40 GB deletion at 90 minutes."""
    rng = random.Random(5)
    total = 500 * GB
    for minute in range(0, 180):
        t = T0 + minute * 60
        free = 100 * GB - 10 * GB * minute / 60 + rng.uniform(-30, 30) * 1_000_000
        if minute >= 90:
            free += 40 * GB
        yield disk(t, free, total)


CASES = {
    "thrashing-synthetic": thrashing_synthetic,
    "flapping-pressure": flapping_pressure,
    "thrashing-restarts": thrashing_restarts,
    "disk-slow-fill": disk_slow_fill,
    "disk-download-spike": disk_download_spike,
    "disk-deletion-during-fill": disk_deletion_during_fill,
}


def write(name: str, records: Iterator[Record], out: Path) -> Path:
    path = out / f"{name}.jsonl"
    with path.open("w", encoding="utf-8") as f:
        f.write(
            f"# Synthetic fixture generated by scripts/make_fixtures.py ({name}).\n"
        )
        for record in records:
            f.write(json.dumps(record, sort_keys=True, separators=(",", ":")) + "\n")
    return path


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=FIXTURES)
    args = parser.parse_args()
    for name, make in CASES.items():
        print(write(name, make(), args.out))


if __name__ == "__main__":
    main()
