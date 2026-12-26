# Changelog

What changed in each release of Roche, for people using it. Add entries under Unreleased as changes land.

## Unreleased

- You get a fresh low disk warning when free space runs low again after recovering for half an hour. Before, one long episode could keep Roche quiet for days. Expect more disk alerts if your disk is often nearly full.
- When a command-line tool such as a compiler or a test run is using lots of memory, Roche now says which project it's working in and which app you started it from, when it can tell. You see it in the memory notification, the menu and `rochectl memory`.
- `rochectl backtest` replays your recorded history and shows how often Roche would alert, how much warning you would get and what it would miss, so you can compare thresholds.
- `rochectl status`, `disk`, `alerts` and `memory` never change the database, and `prune` leaves a database from another version of Roche alone.
- Roche uses much less CPU while lots of files are changing, such as during a big build.
- Roche no longer stops measuring folders for an hour at a time when something else it does is using the CPU, such as keeping up with a burst of file changes.
- The menu shows one short line when something keeps Roche from seeing everything, such as folder measuring being paused or readings falling behind. It shows nothing when all is well.
- `rochectl doctor` checks that Roche is running and can see what it should: up to date readings and folder sizes, Full Disk Access, paused or stuck folder measuring, notifications and the history database. It says what to do about anything that's wrong.
- When Roche has fallen behind on measuring folders, disk alerts, the menu and `rochectl disk` say so, instead of saying it couldn't find what used the space.
- Roche no longer reports that you have no local Time Machine snapshots when your Mac was too busy to answer.
- Disk alerts say "Most of it" only when the named folders account for at least half of the lost space, and not far more than all of it. Otherwise they say what was found and why it doesn't add up, and leave out trivial changes. `rochectl disk` lists the same folders, with everything in `--json`.
- Disk alerts, the menu and `rochectl disk` show a project's worktrees as one entry with their combined growth.
- Disk growth now includes folders created during the period, even after a single measurement, and subtracts folders you have since deleted.
- Roche measures new, busy folders soon after they appear, such as the build folders of a new checkout, and keeps measuring them as they fill up.
- Roche keeps measuring other folders when one folder suddenly takes longer to size.
- See the biggest measured caches and tool storage in the Disk view and `rochectl disk`, even when they haven't grown lately. You can copy scoped cleanup commands for Cargo worktrees, uv, Homebrew, OrbStack and Docker, npm, pnpm and prek.
- `rochectl sample` takes a live reading of memory pressure, swap traffic, the top apps by memory and free disk space.
- `rochectl memory` lists apps by memory use, with how much each grew over the last 15 and 60 minutes once the app has been recording.
- `rochectl status`, `rochectl prune` and `rochectl db-path` inspect and maintain Roche's history database.
- `rochectl record` saves samples to a file and `rochectl replay` shows the alerts Roche would raise for them.
- Roche runs in the menu bar. Its icon shows whether memory and disk are fine, under pressure or need attention.
- The menu shows memory pressure and swap traffic, your top apps by memory and how much they grew, free disk space and how fast it's falling, recent alerts, and a snooze button.
- You get a notification when your Mac starts swapping heavily, naming the apps using the most memory, with buttons to quit the top app, show details or snooze for an hour.
- You get a notification when your disk is about to fill, saying how long you have left, with buttons to reveal the folder that grew most, show details or snooze.
- You get a fresh warning when your disk falls to critically low space again after a brief recovery, and a reminder every four hours while it stays that low.
- Settings let you change every alert threshold, the folders Roche checks hourly, which activity monitor opens, and whether Roche opens at login. A test button sends sample notifications.
- `rochectl alerts` lists the alerts Roche raised.
- Roche works out which folders are growing by watching file changes and measuring changed folders, plus a list of usual suspects (caches, Xcode, simulators, Docker, Downloads, Trash) every hour. Disk alerts and the menu name the folders that grew most.
- The disk view shows a free space graph for the last 6 hours, how many local Time Machine snapshots exist, and the usual cleanup command for well-known caches, ready to copy.
- On first launch, a setup window asks for notifications, Full Disk Access and open at login in one place, and shows each one turning green as you allow it. You can reopen it from Settings › General.
- Roche no longer interrupts you with "would like to access" prompts. Without Full Disk Access it skips Downloads, Documents and other apps' data, and the disk view tells you what it's skipping.
- You get at most 6 notifications an hour, whatever happens.
- Roche keeps itself light: it pauses folder measuring when it's using too much CPU, on low battery, in Low Power Mode or when your Mac is hot, and stops adding to its history when less than 1 GB is free.
- After a restart, Roche catches up on which folders are growing much sooner, because it remembers how long each folder takes to measure.
- Roche no longer sends a "still swapping heavily" reminder after the app causing it has quit and things are calming down.
- The menu and menu bar icon show memory recovering within seconds of swapping easing, and say "Memory is fine" as soon as it is, instead of minutes later. Notifications still wait for things to settle.
- The menu's memory and disk status always agree with the readings shown below them. Moderate swapping at normal pressure now says "Swap traffic is up" instead of "Memory pressure is up", and the disk status turns green as soon as free space recovers.
- App memory in the menu updates as soon as an app quits or you open the menu, instead of at the next scheduled check.
- Heavy swapping no longer sets off a "your disk will be full" warning. Swap files take disk space while memory is short and give it back afterwards, so Roche leaves them out of the forecast.
- `rochectl size` gives up and names the folder if it gets stuck in one for 30 seconds.
- `rochectl disk --window 3h` summarizes free space, the forecast and folder growth. `rochectl size <path>` measures a folder and can compare with `du`.
