# Keeping disk attribution cheap

Roche must average under 0.5% of a core. Sizing is the expensive part of attribution.

## Measurements (2026-11-21, macOS 27.2.1, `rochectl size --compare-du`, warm caches)

| Folder | Size | Files | Roche | `du -skx` | Difference |
| --- | --- | --- | --- | --- | --- |
| `~/Library/Caches` | 43 GB | 1.19 M | 23.8 s | 23.4 s | +0.02% (15 folders unreadable) |
| `~/Developer` | 42 GB | 514 k | 9.7 s | 9.4 s | 0.00% |
| `~/Downloads` | 61 GB | 9.4 k | 0.29 s | 0.12 s | 0.00% |
| `/opt/homebrew` | 11 GB | 143 k | 2.6 s | 1.2 s | 0.00% |

The sizer agrees with `du` and runs at about the same speed: `du` itself uses `getattrlistbulk` through `fts` on current macOS. The cost is the kernel walking a million entries, so the answer is to walk less often, not faster.

## Decisions

1. **Budget of 1 second of sizing per one-minute pass**, at utility QoS. SPEC.md's example was 2 seconds; at full use that would be 3.3% of a core. Walks are resumable, so a 24-second folder finishes over about 24 passes.
2. **Event-driven buckets are re-sized at most every 5 minutes, stretched by cost**: the interval is the larger of 5 minutes and 300 times the last sizing time, so a bucket costs at most about 0.33% of a core while it keeps changing.
3. **Events count only toward their own bucket.** Child events (`~/Library/Caches/com.apple.Safari`) don't mark the watchlist parent (`~/Library/Caches`) as changed, because the child bucket is sized on its own and re-walking the 24-second parent hourly would cost about 0.7% of a core by itself. Growth reports drop a parent when a child accounts for most of its growth.
4. **Watchlist folders**: hourly (capped by rule 2) when they have their own events, otherwise daily. Docker's container folder is always hourly, because its disk image grows inside one long-open file.
5. **Quick folders first, then round-robin walks**: folders whose last sizing took under a second are sized at the start of each pass without taking a walk slot. Up to 8 other walks are in progress at once and each pass splits its budget between them, so small folders finish in their first slice while a first-time walk of a huge folder progresses over many passes. Ordering the queue by cost didn't work on a fresh install, where nothing has been sized yet and the first walk picked was the 24-second `~/Library/Caches`.
6. **Low battery** (under 20% and unplugged) skips sizing; events are still counted.

M6 measures Roche's real CPU use over an hour against the 0.5% goal; revisit these numbers then.
