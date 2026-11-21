# Thrashing thresholds

Status: provisional. The defaults below are tuned from a calm baseline only. A real thrashing episode still needs to be recorded (see [manual checks](../manual-checks.md)) and this file revisited.

## Data so far

- `Tests/RocheCoreTests/Fixtures/calm-baseline.jsonl`: 10 minutes recorded on 2026-11-21 (macOS 27.2.1, 16 GB Apple silicon) while `swift build` and the test suite ran repeatedly. The Mac stayed responsive.
  - Memory pressure was `warning` in every sample. Floorp alone had a 22 GB footprint on a 16 GB machine, and swap used sat at 8.6 GB of 10 GB.
  - Swap traffic (swap-ins plus swap-outs) averaged 4.8 MB/s, peaked at 123 MB/s for a single 5-second sample, and peaked at 27 MB/s averaged over 45 seconds.

## Decisions

1. **Swap threshold 40 MB/s, not SPEC.md's 20 MB/s.** With 20 MB/s the calm baseline raises a thrashing alert three minutes in, from a burst while compiling. 40 MB/s gives about 1.5 times headroom over the observed 45-second peak. The synthetic episode fixtures use 50 to 110 MB/s, which is typical of a Mac that is visibly struggling but is an assumption until a real recording exists.
2. **The episode ends once pressure is below critical, not only at normal.** SPEC.md says to exit after pressure has been normal for 3 minutes. This Mac sits at warning pressure for hours with no swap traffic, so requiring normal would keep an episode open indefinitely and send a reminder every 15 minutes. The exit still requires swap traffic under a quarter of the threshold for 3 minutes.
3. **Entering still requires warning pressure throughout the 45-second window**, plus the window average above the threshold. Swap bursts at normal pressure only mark the state `elevated`.
4. **`elevated` holds for 60 seconds before dropping to `calm`**, so the menu bar icon doesn't flicker with short bursts. This doesn't affect alerts.
5. **Re-notify within an episode** after 15 minutes (SPEC.md), or when the top app changes, but not sooner than 5 minutes after the last notification so two apps of similar size don't trade places every sample.

## Revisit when

- A real thrashing recording exists: check that the 45-second average clears 40 MB/s within a minute of the Mac feeling slow, and that the calm baseline still stays quiet.
- Users on 8 GB Macs report missed or spurious alerts; the threshold may need to scale with physical memory.
