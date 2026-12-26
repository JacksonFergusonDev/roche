import itertools
import json
from pathlib import Path

from make_fixtures import CASES, write


def test_every_case_writes_time_ordered_json_lines(tmp_path: Path) -> None:
    for name, make in CASES.items():
        path = write(name, make(), tmp_path)
        lines = [
            line for line in path.read_text().splitlines() if not line.startswith("#")
        ]
        records = [json.loads(line) for line in lines]
        assert records, name
        times = [r["time"] for r in records]
        assert times == sorted(times), name
        assert {r["kind"] for r in records} <= {"memory", "apps", "disk", "bucket"}


def test_restarting_bursts_outlast_the_episode_exit() -> None:
    records = list(CASES["thrashing-restarts"]())
    heavy = [r["time"] for r in records if r["kind"] == "memory" and r["pressure"] > 1]
    lulls = [b - a for a, b in itertools.pairwise(heavy) if b - a > 5]
    # Each lull has to be longer than the 3 quiet minutes that end an episode.
    assert len(lulls) == 3
    assert min(lulls) > 180 + 45


def test_generation_is_deterministic(tmp_path: Path) -> None:
    first = write("a", CASES["flapping-pressure"](), tmp_path).read_text()
    second = write("a", CASES["flapping-pressure"](), tmp_path).read_text()
    assert first == second
