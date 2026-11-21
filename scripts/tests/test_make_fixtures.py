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


def test_generation_is_deterministic(tmp_path: Path) -> None:
    first = write("a", CASES["flapping-pressure"](), tmp_path).read_text()
    second = write("a", CASES["flapping-pressure"](), tmp_path).read_text()
    assert first == second
