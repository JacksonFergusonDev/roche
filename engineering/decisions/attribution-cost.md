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

1. **Budget of 0.25 seconds of sizing per one-minute pass**, at utility QoS, so sizing can never use more than 0.42% of a core. SPEC.md's example was 2 seconds (3.3% at full use); the first version used 1 second and measured 1.3% overall (see below). Walks are resumable, so a 24-second folder finishes over about 96 passes, which only matters on a fresh install.
2. **Event-driven buckets are re-sized at most every 5 minutes, stretched by cost**: the interval is the larger of 5 minutes and 1500 times the last sizing time, so a bucket costs at most about 0.07% of a core while it keeps changing. With the first factor, 300, each busy system folder (`/private/var/folders`, `/private/var/db`, `~/Library/Preferences`) could take 0.33% by itself and several were re-sized every 5 minutes.
3. **Events count only toward their own bucket.** Child events (`~/Library/Caches/com.apple.Safari`) don't mark the watchlist parent (`~/Library/Caches`) as changed, because the child bucket is sized on its own and re-walking the 24-second parent hourly would cost about 0.7% of a core by itself. Growth reports drop a parent when a child accounts for most of its growth.
4. **Watchlist folders**: hourly (capped by rule 2) when they have their own events, otherwise daily. OrbStack and Docker Desktop are always hourly, because their disk images grow inside long-open files. Known caches without a measurement in the last day take priority over old event backlogs.
5. **New folders and known folders share each pass** (2026-12-25). A folder is new while it has never been measured, and a folder created recently with nothing in it before (rule 7) stays new until three hours after its creation, because it's probably still filling up. New folders get half of a pass, or three quarters while one with 1,000 or more events since its last measurement is waiting or walking, and known folders get the rest; either side takes what the other doesn't use. Among new folders, the one with the most events gets three quarters of the new time, re-ranked each pass, and may walk in a slot of its own, so huge unmeasured folders can't keep a busy one waiting. The others take turns, two at a time, so each finishes while its size is current. Known folders split their time evenly between quick folders (sized in under an eighth of a pass, the smallest slice they can get) and four resumable walks. A quick walk that runs out of time joins the resumable queue for its next attempt. The plan is `SizingPlan` and `SizingPass` in RocheCore.

   Before this, `BucketTracker.due` ranked every changed folder measured before above every changed folder never measured, and slow folders measured before sat in front of new ones in the resumable queue and kept refilling its slots, so six new Cargo `target` folders went unmeasured for over three hours. A first version that only reserved a share for never-measured folders measured each young folder once, while it was tiny, and then lost track of it. `BusyNewFoldersRegressionTests` simulates six build folders that grow for an hour (3 seconds to walk when full) among 880 small and 20 slow folders: about 37% of their current size is measured 30 minutes after they appear and 52% after 85 minutes, against 8% and 10% with that first version. The budget limits this: six full walks are 18 seconds of work, and 85 minutes of passes give new folders about 16.

   The cost falls on known folders. While new folders are busy, small ones are re-measured about a third as often, and slow ones (10 to 20 seconds) may not be re-measured for hours. Priority watchlist baselines still finish, but with a busy folder present, four unmeasured 20-second ones took up to six hours in simulation.
6. **Low battery** (under 20% and unplugged) skips sizing; events are still counted.
7. **A folder created inside a report's window grew from zero** (2026-12-25), even if it was measured only once. The evidence is the folder's birth time, read with one `fstat` when its walk opens it, and stored (`bucket_sizes.created`) only when Roche had never measured the folder or last found it missing or empty, and then on later measurements of the same folder. A first measurement alone is not evidence, and neither is a new birth time over a folder that held something when last measured, since it may have been deleted and recreated with contents before the window; two measurements still give its net change. A folder Roche couldn't read at all was not seen empty. A measurement that finds the folder missing counts as zero bytes, and its starting point is then the last measurement before the window, however old, so a deleted worktree is subtracted. App bundles never count from zero, because an update replaces the folder.

   A birth time says the folder is new, not that its bytes are. APFS clones (`cp -c`, pnpm and other package managers), files moved in from elsewhere, and deleting and reinstalling a folder Roche never measured all count as growth from zero. So an alert says "Most of it" only when the named folders cover at least half the drop and no more than twice the drop. Above that it lists them and says they grew more than free space fell. Twice leaves room for real growth while something else freed space.

Not addressed: on the Mac this was measured on, about 25 walks a day of empty folders under `~/Library/Containers` took 5 seconds each, apparently in a single blocking call, which overshoots the pass deadline by that much.

## M6 measurement (2026-11-21)

The first steady-state hour used 1.31% of a core: about 0.46 s a minute in sizing and 0.28 s a minute rebuilding the menu's 3-hour growth report on every memory tick, even with the menu closed. `GrowthReport.removingNested` compared every bucket with every other and rebuilt the list for each match, which is cubic in the roughly 400 buckets a real Mac has. The report is now cached for a minute or until new sizes arrive, and the nesting check binary-searches each folder's contents in byte-sorted paths. With rules 1 and 2 above, awake CPU measured 0.28% and memory 24 to 28 MB; [manual-checks.md](../manual-checks.md) has the details.
