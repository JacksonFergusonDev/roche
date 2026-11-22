import pytest

from memory_hog import (
    CHUNK,
    GB,
    Limits,
    Reading,
    Step,
    next_step,
    parse_swap_used,
    started_swapping,
)

LIMITS = Limits(overshoot=2 * GB, maximum=16 * GB, min_free=8 * GB)


def test_parses_swap_usage() -> None:
    text = "total = 3072.00M  used = 1843.25M  free = 1228.75M  (encrypted)"
    assert parse_swap_used(text) == int(1843.25 * 1024**2)
    assert (
        parse_swap_used("total = 0.00M  used = 0.00M  free = 0.00M  (encrypted)") == 0
    )
    assert parse_swap_used("total = 4.00G  used = 1.50G  free = 2.50G") == int(1.5 * GB)


def test_rejects_unexpected_swap_output() -> None:
    with pytest.raises(ValueError, match="unexpected"):
        parse_swap_used("nothing here")


def test_swapping_starts_after_more_than_a_chunk() -> None:
    assert not started_swapping(GB, GB + CHUNK)
    assert started_swapping(GB, GB + CHUNK + 1)


def test_grows_until_swapping_then_overshoots() -> None:
    assert next_step(LIMITS, 0, None, Reading(10 * GB, 0, 20 * GB)) is Step.GROW
    assert next_step(LIMITS, 0, 10 * GB, Reading(11 * GB, GB, 20 * GB)) is Step.GROW
    assert next_step(LIMITS, 0, 10 * GB, Reading(12 * GB, 2 * GB, 20 * GB)) is Step.HOLD


def test_never_exceeds_the_maximum() -> None:
    assert next_step(LIMITS, 0, None, Reading(16 * GB, 0, 20 * GB)) is Step.HOLD


def test_stops_growing_when_disk_is_low_and_lets_go_when_very_low() -> None:
    assert next_step(LIMITS, 0, None, Reading(4 * GB, 0, 7 * GB)) is Step.HOLD
    assert next_step(LIMITS, 0, None, Reading(4 * GB, 0, 3 * GB)) is Step.RELEASE
