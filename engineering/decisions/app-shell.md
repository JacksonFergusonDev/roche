# App shell

## Status item instead of MenuBarExtra

SPEC.md suggests `MenuBarExtra`. Roche uses an `NSStatusItem` with an `NSPopover` hosting the SwiftUI menu instead, because SPEC.md also asks for a **Show details** notification button that opens the popover at the memory or disk view, and `MenuBarExtra` has no public API to open its window from code. The SwiftUI `Settings` scene is still used for the settings window. Revisit if a later SDK adds a way to present a `MenuBarExtra` programmatically.

## App sampling interval under pressure

SPEC.md leaves open whether to sample app groups every 10 seconds while pressure is elevated or only while thrashing. Measured with `rochectl bench` (release build, 2026-11-21): one process pass over about 700 processes costs 0.65 ms with the path cache warm. At 10-second intervals that is under 0.01% of a core, so Roche follows SPEC.md's schedule: every 10 seconds whenever pressure is warning or critical, every 60 seconds otherwise. This Mac sits at warning pressure most of the time, so the 10-second rate is the common case here, which is fine at that cost.

## Free space sparkline

The disk view shows a sparkline of free space over the last 6 hours, drawn with a SwiftUI `Path` from samples the engine already holds in memory. It costs nothing extra to collect and only renders while the popover is open, so it stays.

## Notification state across restarts

The disk detector's alert state and the last disk notification are saved in the `state` table (`disk.notice`). On launch, a notice younger than 24 hours is restored, so relaunching (or logging in) doesn't repeat a disk alert unless things get worse. Thrashing episodes are not restored; the memory window is only 45 seconds and restarts are rare during an episode.

## Debug alert channel

`rochectl replay <fixture> --post` sends each alert the fixture would raise to the running app through a distributed notification. The app listens only when its `DebugAlerts` default is set (`defaults write me.jacksonferguson.roche DebugAlerts -bool true`), and it restamps alerts to the current time before posting and saving them.
