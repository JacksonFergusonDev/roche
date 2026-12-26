# Roche build specification

Roche is a macOS menu bar agent that warns you before your Mac grinds to a halt. It watches for two things: swap thrashing and a disk that is about to fill. When either starts, it sends one notification that says what is happening, which apps or folders are responsible, and the quickest fix, with buttons that apply the fix.

The name comes from the Roche limit, the distance at which a body gets pulled apart. Roche's job is to tell you before you cross it.

This file is the build contract. Read it in full, then work through the milestones in order. [AGENTS.md](AGENTS.md) covers how to work in this repository, and [PROGRESS.md](PROGRESS.md) records where the build stands.

## Goals

1. **Thrashing alert.** Within about a minute of sustained swap thrashing starting, notify with the top memory users (grouped by app), how much each grew recently, and a one-click action such as **Quit Chrome**.
2. **Disk forecast.** Warn well before the disk fills, based on how fast free space is falling, not only on a fixed threshold. Example: "At this rate your disk will be full in about 40 minutes. 18 GB of the last 3 hours' growth is in `~/Library/Developer/CoreSimulator`."
3. **History.** Keep a compact time series of memory and disk state so that alerts and the menu can answer "what changed?" rather than only "what is big?".
4. **Light footprint.** Averaged over an hour: under 0.5% of one CPU core and under 50 MB of memory. Roche must never be the cause of the problem it reports.

## Non-goals for v1

- Linux or Windows support.
- Killing processes without the user clicking a button.
- A full disk-usage browser like DaisyDisk. Roche explains growth; it does not map the whole disk.
- Mac App Store distribution, sandboxing, notarization. Ad hoc signing for local use is enough.
- CPU, battery, network or thermal monitoring.

## Platform and toolchain

- Swift 6 language mode with strict concurrency, built with Swift Package Manager. No Xcode project. The local toolchain is Swift 6.4; keep `swift-tools-version: 6.0` so the GitHub `macos-26` runner can build it.
- Deployment target macOS 15. The development Mac runs macOS 27 on Apple silicon.
- Frameworks: SwiftUI (`MenuBarExtra`, settings window), AppKit (`NSRunningApplication`, `NSWorkspace`), UserNotifications, ServiceManagement (`SMAppService`), CoreServices (FSEvents), Darwin (mach, sysctl, libproc), SQLite3 from the SDK, `os.Logger`.
- Third-party dependencies: only `swift-argument-parser` for `rochectl`. Anything else needs a reason recorded in `engineering/decisions/`.
- Bundle identifier `me.jacksonferguson.roche`. Logging subsystem is the same string.

## Architecture

```text
Sources/
  RocheCore/     Library. Sampling, storage, detection, forecasting, attribution, message text. No AppKit or SwiftUI.
  Roche/         The menu bar app. Scheduling, notifications, actions, menu, settings, login item.
  rochectl/      Command-line tool over RocheCore and the shared database, for inspection and debugging.
Tests/
  RocheCoreTests/  Swift Testing suites with recorded fixtures.
scripts/         Python (uv) helpers: app bundle assembly and anything else that is not Swift.
Resources/       Info.plist template, app icon later.
```

### Layering rules

- Every OS reading goes through a protocol in RocheCore (`MemorySampler`, `ProcessSampler`, `ProcessInspector`, `ProjectFiles`, `DiskSampler`, `DirectorySizer`, `FileEventSource`, `Clock`). The real implementations call the OS; tests use fakes fed from fixtures. Detectors and forecasters are pure functions or small state machines over sample sequences, so every alert decision can be unit tested without the OS.
- The app target owns timing and presentation only. If logic could be tested without a UI, it belongs in RocheCore.
- `rochectl` reads the same database the app writes (SQLite WAL mode allows a reader alongside the writer). It must never write samples while the app is running, except through explicit commands such as `rochectl prune`.
- Message text (titles, bodies, button labels) is generated in RocheCore from a typed `Alert` value, so it can be snapshot tested.

## Memory monitoring

### Signals

Collect these every 5 seconds. They are cheap system calls.

| Signal | Source | Notes |
| --- | --- | --- |
| Pressure level | `sysctlbyname("kern.memorystatus_vm_pressure_level")` | 1 normal, 2 warning, 4 critical. Same value as Activity Monitor's pressure graph. |
| Pressure events | `DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical])` | Wakes Roche immediately on a transition instead of waiting for the next tick. |
| Swap ins and outs | `host_statistics64(HOST_VM_INFO64)` → `vm_statistics64.swapins`, `.swapouts` | Cumulative counters. Store deltas per second. These are the core thrashing signal. |
| Compressor | same struct: `compressions`, `decompressions`, `compressor_page_count` | Heavy decompression with swap-ins means the working set doesn't fit. |
| Page ins | same struct: `pageins` | Context only; file-backed page ins are normal. |
| Swap used | `sysctlbyname("vm.swapusage")` → `xsw_usage` | Context only. A large but idle swap file is not a problem and must never trigger an alert. |
| Physical memory | `sysctlbyname("hw.memsize")` | For percentages in messages. |

Page counts are in units of `vm_kernel_page_size` (16 KB on Apple silicon). Convert to bytes before storing.

### Per-app memory

- List processes with `proc_listallpids`. For each, read `proc_pid_rusage(pid, RUSAGE_INFO_V6)` and use `ri_phys_footprint`. That is the number in Activity Monitor's Memory column, so what Roche says will match what the user sees there. Skip processes that return `EPERM` (other users and root); report what is visible.
- Group processes by app: resolve the executable with `proc_pidpath` and take the outermost `*.app` component of the path, so `Google Chrome Helper (Renderer)` counts toward Google Chrome. Processes outside an app bundle are grouped by executable name. Use `NSRunningApplication(processIdentifier:)` in the app target for display names, icons and quitting.
- Sample every 60 seconds normally and every 10 seconds while pressure is warning or critical. Store the top 20 groups per sample.
- Report growth: each group's footprint now against 15 and 60 minutes ago.
- For command-line groups that are about to be shown (in an alert, the menu or `rochectl memory`), say where they came from: the app that started them, found by walking parent processes, and the project they work in, found from their working directory. Leave out what isn't known. It never changes how processes are grouped or when Roche notifies. See [process origin](engineering/decisions/process-origin.md).

### Thrashing detector

A state machine in RocheCore with states `calm`, `elevated`, `thrashing`, and hysteresis so it doesn't flap.

- Enter `thrashing` when, over a sliding 45-second window, pressure is at least warning and swap traffic (swap-ins plus swap-outs) averages at least the threshold, or pressure is critical for 30 seconds.
- Exit when pressure has been normal and swap traffic below a quarter of the threshold for 3 minutes.
- Starting thresholds: 20 MB/s combined swap traffic. These are guesses. Milestone 1 includes recording a baseline from normal use and recording a real thrashing episode, then tuning the defaults from that data and writing down the reasoning in `engineering/decisions/thresholds.md`.
- All thresholds are settings with defaults, not constants.

### Thrashing notification

One notification per episode. Re-notify only if the episode continues for 15 minutes or the top offender changes.

- Title: "Your Mac is short on memory"
- Body: what is happening in one sentence, then the top three apps with footprint and recent growth. Example: "macOS is swapping heavily, which is why things feel slow. Google Chrome 9.1 GB (up 3.4 GB in the last hour), Xcode 6.2 GB, Slack 1.8 GB."
- When the largest command-line app among the three has a known origin, and it is the top app or at least a quarter of the top app's footprint, put the origin beside its name, in a sentence of its own. The first sentence then drops "which is why things feel slow" to make room. Example: "macOS is swapping heavily. test-runner (my-app, from Terminal) 40 GB, up 12 GB in the last hour. Slack 1.8 GB, Browser 1.2 GB." Never explain a smaller command-line app instead.
- Actions: **Quit <top app>** (graceful `NSRunningApplication.terminate()`, never force), **Show details** (opens the menu bar popover at the memory view), **Snooze 1 hour**.
- If the top consumer is not an app that can be quit gracefully (a daemon or a CLI process), name it and offer **Open Activity Monitor** instead of a quit button. Make the activity monitor app a setting, since the user prefers NeoHtop; open it by bundle identifier, falling back to Activity Monitor.

## Disk monitoring

### Free space samples

- Watch the data volume (`/System/Volumes/Data`, or the volume containing the user's home folder). Every 60 seconds, record:
  - `volumeAvailableCapacityForImportantUsage` (what Finder shows; includes purgeable space macOS can free),
  - `volumeAvailableCapacity` (free right now, from `statfs`),
  - `volumeTotalCapacity`.
- Forecast and alert on `volumeAvailableCapacity`, because that is what a running download or build actually has. Show both numbers in details so the purgeable difference is visible.

### Forecast

- Fit free space against time over the last 60 minutes with a robust slope estimator (Theil-Sen, the median of pairwise slopes), so one large deletion or copy doesn't dominate. Also compute a 10-minute slope to catch fast spikes such as a large download.
- Time to full = free bytes / falling rate, using the larger of the two rates when both are falling.
- Raise a `disk` alert when any of these hold:
  - time to full is under 2 hours and free space is under 25% of total,
  - time to full is under 20 minutes (regardless of percentage),
  - free space is under 10 GB or 5% of total, whichever is larger (the fixed floor, as a backstop).
- Clear after free space has been above the floor and not falling for 30 minutes. Re-notify when time to full halves to under an hour, when free space under the floor halves, or when it falls below the floor again after 30 monitored minutes at or above 125% of it. Thresholds are settings.

### Attribution

Answering "because of ___" is the hard part. Do not walk the whole disk on a schedule.

1. **FSEvents for where.** Run one `FSEventStream` on `/System/Volumes/Data` with directory-level events (no `kFSEventStreamCreateFlagFileEvents`) and a latency of about 10 seconds. Fold each event path into a *bucket*: the path truncated to a meaningful depth (for example `~/Library/Caches/<app>`, `~/Library/Developer/Xcode/DerivedData`, `~/Downloads`, `<repo>/node_modules`, `/Library/...`). Keep a per-bucket count of events, and persist the stream's last event ID so Roche resumes after restarts without a rescan.
2. **Sizing for how much.** For buckets with events since they were last sized, and at most every 5 minutes per bucket, measure allocated size with `getattrlistbulk` requesting `ATTR_FILE_ALLOCSIZE` (and directory recursion by hand). This is many times faster than `FileManager.enumerator` and gives the same allocated-size figure `du` reports. Never use `FileManager.enumerator` in this path. Cap the work per pass (time budget, for example 2 seconds per minute) and run at utility QoS.
3. **Known culprits.** Size a fixed watchlist hourly whether or not events arrive, because some growth (sparse VM disks, APFS snapshots) doesn't show up as ordinary events: `~/Library/Caches`, `~/Library/Developer/Xcode/DerivedData`, `~/Library/Developer/CoreSimulator`, `~/Library/Containers/com.docker.docker` (Docker.raw), `~/Library/Application Support/MobileSync/Backup`, `~/Downloads`, `~/.Trash`, `~/Library/Containers/*/Data/Library/Caches`, Homebrew's cache (`brew --cache`, resolved once), `~/.cache`, `~/Library/Caches/pnpm` and `~/.npm`, `~/.cargo/registry`, `~/Library/Caches/uv`. Make the list a setting.
4. **APFS local snapshots.** Each hour, count local snapshots by running `tmutil listlocalsnapshots /` and record the count. When free space is low and snapshots exist, mention them; they are often the invisible cause.
5. **Growth report.** For a window (1, 3, 6, 24 hours), list buckets by size increase, using the earliest and latest size samples inside the window. A folder created inside the window counts as growing from zero, and a project's worktrees count as one entry. The alert names the top three. The total explained versus the total free-space drop is shown so it's clear when most of the growth is unaccounted for.

Notes:

- Reading some folders requires Full Disk Access. When sizing fails with `EPERM`, record the bucket as unreadable, say so in details, and show a one-time hint with a button that opens System Settings › Privacy & Security › Full Disk Access (`x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`). Do not request it at first launch.
- APFS clones and hard links make allocated sizes overcount. Accept this for v1 and note it in details.

### Cache and tool storage

Show recently measured known caches and container storage by allocated size in Disk details and `rochectl disk`, including quiet folders. Include growth when there are two comparable measurements in the selected window. Show that allocated size is an estimate of space in use. Cleanup tools may only reclaim part of it.

Watch OrbStack's group container hourly, as with Docker Desktop. Keep their storage separate and use the named Docker context and builder for cleanup suggestions. Offer an inspection command and a command that prunes only older unused build cache. Leave images, volumes, containers and VM disks to the user.

Use FSEvents to discover active Cargo `target` directories under the home folder when they have a cache tag and a neighboring Cargo manifest. The watchlist can measure quiet worktrees on request. Offer copyable, scoped commands to preview and clean build output, and use package managers' own cache maintenance for uv, Homebrew, npm, pnpm and prek. Roche never runs cleanup commands.

### Disk notification

- Title: "Your disk will be full in about 40 minutes" or "Your disk is almost full (6.2 GB left)".
- Body: free space and how fast it's falling, then the top growth buckets for the window that best explains the drop. Example: "Free space fell 21 GB in the last 3 hours. Most of it: CoreSimulator +14 GB, Downloads +5.1 GB." Say "Most of it" only when the named folders account for at least half of the drop; otherwise say what was found, if anything, and that most of the drop isn't accounted for.
- Actions: **Reveal <top bucket>** in Finder, **Show details**, **Snooze 1 hour**. For known caches, details may show the usual cleanup command (for example `xcrun simctl delete unavailable`, `brew cleanup`) as text to copy. Roche never deletes anything itself.

## Storage

- SQLite database at `~/Library/Application Support/Roche/roche.sqlite`, WAL mode, using the SDK's `SQLite3` module behind a small typed wrapper in RocheCore. Schema versioned with `PRAGMA user_version` and forward-only migrations, each tested.
- Tables (shape, not final): `memory_samples` (5 s), `app_memory_samples` (top groups), `disk_samples` (60 s), `bucket_sizes`, `fsevent_buckets` (event counts per bucket per hour), `snapshot_counts`, `alerts` (every alert raised, with its payload, for the menu's history and for tuning), `state` (key-value: FSEvents last event ID and so on).
- Retention: raw memory samples 48 hours; app samples and disk samples 14 days; hourly rollups (min, max, mean) for 1 year; bucket sizes 90 days. Prune once an hour. Target database size under 100 MB.
- Write in batches inside transactions. Never block the main actor on disk I/O.

## The app

- `LSUIElement` agent: no Dock icon. A `MenuBarExtra` with an SF Symbol that reflects state (calm, elevated, alert).
- The menu shows: memory pressure and swap traffic now, top five apps by footprint with growth, free space, time to full if falling, top growth buckets for the last 3 hours, recent alerts, Snooze, Settings, Quit.
- Settings window (SwiftUI `Settings` scene): thresholds, watchlist, which activity monitor app to open, launch at login (`SMAppService.mainApp`), notification test button.
- Notifications through `UNUserNotificationCenter` with registered categories and actions. Request authorization on first launch with a short explanation in the menu if it is denied.
- Scheduling: one `actor` per sampler driven by `DispatchSourceTimer` with generous leeway so the system can coalesce wake-ups. Utility QoS. Pause disk sizing on low battery (below 20% and unplugged).

## rochectl

A command-line tool over RocheCore, built with `swift-argument-parser`. It exists so you and coding agents can inspect behavior without the menu bar. Every command supports `--json`, with stdout limited to the JSON payload.

- `rochectl sample`: take one live reading of every signal and print it.
- `rochectl status`: current state from the database (detector states, latest samples, forecast).
- `rochectl memory --top 10`: app groups with footprint and growth, and where command-line groups came from.
- `rochectl disk --window 3h`: free space history summary, forecast and growth report.
- `rochectl alerts --since 24h`: alerts raised.
- `rochectl size <path>`: size a directory with the `getattrlistbulk` sizer and print time taken (benchmark and check against `du -sk`).
- `rochectl replay <fixture>`: run the detectors over a recorded fixture and print the alerts they would raise.
- `rochectl backtest`: replay the database through the detectors, read only, and score the alerts.
- `rochectl record --duration 10m --out <file>`: record raw memory and disk samples to a fixture file, for tuning and tests.
- `rochectl prune`, `rochectl db-path`.

## Testing

- Swift Testing (`import Testing`) for RocheCore. Every detector, forecaster, bucketing rule, growth report, migration and message template has tests.
- Fixtures in `Tests/RocheCoreTests/Fixtures/` as JSON lines of samples. Include at least: calm baseline, a real thrashing episode recorded with `rochectl record`, a slow disk fill, a fast download spike, a large deletion during a fill (forecast must not panic), and a flapping-pressure case (hysteresis must hold).
- The `getattrlistbulk` sizer is tested against a temporary directory tree with known file sizes, including nested directories, symlinks (not followed) and an unreadable directory.
- Database tests use a temporary directory, never the real Application Support path.
- Manual checks live in [engineering/manual-checks.md](engineering/manual-checks.md). Claim a manual check only after running it.

## Build, bundle and install

Notifications and login items need a real app bundle with a bundle identifier, so `swift run` alone is not enough for the app.

- `just bundle` builds release, then `scripts/bundle.py` assembles `build/Roche.app` (executable, `Info.plist` from `Resources/Info.plist` with the version filled in) and signs it ad hoc. It already exists in the skeleton; extend it as needed.
- `just install` copies the bundle to `~/Applications/Roche.app` (quitting a running copy first) and opens it. Launch at login is a setting in the app.
- `just run` bundles and opens the bundle from `build/` for development. `just logs` streams the app's log.
- If notifications don't appear from the ad hoc signed bundle, check the bundle identifier, signing (`codesign -dv`), and System Settings › Notifications before changing the approach. Record what you find in `engineering/`.

## Milestones

Work in order. Each milestone ends with its tests passing, a commit (or a squash-merged PR, per AGENTS.md) and PROGRESS.md updated.

### M0. Skeleton check

- Confirm `swift build`, `swift test`, `just bundle` and the hooks work on the skeleton. Fix anything that doesn't. Add `swift-argument-parser`.

### M1. Live samplers and rochectl sample

- Memory, process and disk samplers behind protocols. `rochectl sample` and `rochectl memory` print real numbers.
- Check numbers against Activity Monitor (pressure, footprints) and `df`/Finder (free space). Note any differences in `engineering/`.
- `rochectl record` exists. Record a calm baseline fixture.

### M2. Storage

- Database wrapper, schema, migrations, retention, batch writes. `rochectl status` reads it.

### M3. Detection and forecasting

- Thrashing state machine, disk forecast, alert model, message text, cooldown and snooze logic. Fixture tests for every case listed under Testing. `rochectl replay` works.

### M4. App shell

- Menu bar app wiring the samplers, storage and detectors on schedules. Notifications with actions, including Quit and Reveal. Settings window, launch at login. `just install` gives a working agent.
- Manual check: fire each notification type with the Settings test button and with `rochectl replay` against a running app (add a debug-only mechanism for this if needed).

### M5. Disk attribution

- FSEvents bucketing with resumable event IDs, `getattrlistbulk` sizer with time budget, watchlist, snapshot count, growth report. Disk alert names the buckets. `rochectl disk` and `rochectl size` work.
- Manual check: write a few GB to a temporary folder in `~/Downloads` and confirm the growth report attributes it, then delete it.

### M6. Tuning and polish

- Record a real thrashing episode (see manual checks), tune thresholds, write `engineering/decisions/thresholds.md`.
- Measure Roche's own CPU and memory over an hour of normal use; meet the footprint goal or record why not.
- README written for a first-time reader with install steps. CHANGELOG entries for user-visible features.

## Open questions to settle while building

Decide these yourself, record the decision in `engineering/decisions/`, and move on.

- Bucket depth rules for paths outside the user's home folder.
- Whether to use the 10-second sampling for app groups while elevated or only while thrashing, depending on measured cost.
- Whether a compact sparkline of free space in the menu is worth its cost.
