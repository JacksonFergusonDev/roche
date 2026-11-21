# Changelog

What changed in each release of Roche, for people using it. Add entries under Unreleased as changes land.

## Unreleased

- `rochectl sample` takes a live reading of memory pressure, swap traffic, the top apps by memory and free disk space.
- `rochectl memory` lists apps by memory use, with how much each grew over the last 15 and 60 minutes once the app has been recording.
- `rochectl status`, `rochectl prune` and `rochectl db-path` inspect and maintain Roche's history database.
- `rochectl record` saves samples to a file and `rochectl replay` shows the alerts Roche would raise for them.
- Roche runs in the menu bar. Its icon shows whether memory and disk are fine, under pressure or need attention.
- The menu shows memory pressure and swap traffic, your top apps by memory and how much they grew, free disk space and how fast it's falling, recent alerts, and a snooze button.
- You get a notification when your Mac starts swapping heavily, naming the apps using the most memory, with buttons to quit the top app, show details or snooze for an hour.
- You get a notification when your disk is about to fill, saying how long you have left, with buttons to reveal the folder that grew most, show details or snooze.
- Settings let you change every alert threshold, the folders Roche checks hourly, which activity monitor opens, and whether Roche opens at login. A test button sends sample notifications.
- `rochectl alerts` lists the alerts Roche raised.
- Roche works out which folders are growing by watching file changes and measuring changed folders, plus a list of usual suspects (caches, Xcode, simulators, Docker, Downloads, Trash) every hour. Disk alerts and the menu name the folders that grew most.
- The disk view shows a free space graph for the last 6 hours, how many local Time Machine snapshots exist, and the usual cleanup command for well-known caches, ready to copy.
- If some folders can't be read without Full Disk Access, the disk view says so once, with a button to the right Settings pane.
- `rochectl disk --window 3h` summarizes free space, the forecast and folder growth. `rochectl size <path>` measures a folder and can compare with `du`.
