import pytest

from memory_hog import CHUNK, GB, MB, Limits, Reading, Step, next_step, parse_swap_bytes

LIMITS = Limits(target=100 * MB, maximum=16 * GB, min_free=8 * GB)

VM_STAT = """Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                                     7440.
Swapins:                                        2100.
Swapouts:                                     133656.
"""


def test_parses_swap_traffic_from_vm_stat() -> None:
    assert parse_swap_bytes(VM_STAT) == (2100 + 133656) * 16384


def test_rejects_unexpected_vm_stat_output() -> None:
    with pytest.raises(ValueError, match="unexpected"):
        parse_swap_bytes("Pages free: 1.")


def test_grows_while_memory_still_keeps_up() -> None:
    # Swap growing at the start, while macOS pushes other apps out, isn't thrashing yet.
    assert next_step(LIMITS, Reading(5 * GB, 0, 20 * GB)) is Step.GROW
    assert next_step(LIMITS, Reading(5 * GB, 40 * MB, 20 * GB)) is Step.GROW


def test_keeps_its_size_once_thrashing() -> None:
    assert next_step(LIMITS, Reading(11 * GB, 150 * MB, 20 * GB)) is Step.KEEP


def test_never_exceeds_the_maximum() -> None:
    assert next_step(LIMITS, Reading(16 * GB - CHUNK, 0, 20 * GB)) is Step.GROW
    assert next_step(LIMITS, Reading(16 * GB, 0, 20 * GB)) is Step.KEEP


def test_stops_growing_when_disk_is_low_and_lets_go_when_very_low() -> None:
    assert next_step(LIMITS, Reading(4 * GB, 0, 7 * GB)) is Step.KEEP
    assert next_step(LIMITS, Reading(4 * GB, 500 * MB, 3 * GB)) is Step.RELEASE
