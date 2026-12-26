# Where command-line processes came from

Most memory alerts on the development Mac (7 of the last 11 on 2026-12-26) were led by a compiler or a test binary. A bare executable name can't be traced to anything when several terminals, editors and coding agents run at once, so Roche names the project and the app that started it. `OriginResolver` and `ProjectFinder` in RocheCore hold the rules.

## The app

Walk parents from each process to the nearest one that is an app's main program: an executable sitting directly in `<name>.app/Contents/MacOS`, outside any framework and any bundle's `Contents/Developer` or `Contents/Resources`.

- **Public APIs only.** `proc_pidinfo` with `PROC_PIDTBSDINFO` gives the parent and start time of your own processes. Terminals start shells through `login`, which runs as root and refuses that, so the walk falls back to `PROC_PIDT_SHORTBSDINFO`, which gives the parent of any process but no start time. Without the fallback Terminal and iTerm would never be found (checked on macOS 27.2).
- **Orphans say nothing.** A chain that reaches launchd without passing an app (a detached tmux server, a `nohup` job) names no app. macOS's "responsible process" would sometimes answer, but it's private.
- **Reused pids.** A parent that started after its child has taken over an exited parent's pid, and ends the walk. The sampled process itself is checked against its `ri_proc_start_abstime` from the sample.
- **Tools inside a bundle aren't the app.** `/usr/bin/make`, `/usr/bin/python3` and `git` run from inside Xcode.app, so taking any bundled ancestor read "started from Xcode" for work started elsewhere (seen on 2026-12-26). Those are walked past, and if nothing further up is an app, none is named.
- **Runtimes under `Application Support`.** A command-line runtime an app downloads there can be a whole bundle of its own. Roche names it only when nothing further up is an app.

## The project

From the process's working directory (`PROC_PIDVNODEPATHINFO`): the nearest repository, else the nearest folder with a project manifest, else the folder itself. The repository wins over a manifest below it, because a crate or package called `core` says less than the repository's name. A linked worktree's `.git` file points into the main repository, so it reads as "my-app worktree fix-login".

- `/` and the home folder are no project, and a `.git` in the home folder is never one.
- `node_modules` and `.build` belong to the project holding them.
- Build caches, package registries, system folders and unmarked temporary folders say nothing, so the parent's folder is tried instead. This is how a dependency's compiler run under Cargo gets the project that asked for it.
- Hidden folders directly in the home folder and `~/Library` hold tools' own files, some of them repositories (`~/.nvm`, editor extensions, global packages). Only a linked worktree there counts.
- An unmarked folder is not named if it is directly in the home folder (`~/Developer`), is `/Users` or a home folder, or has a generic name such as `src` or `build`. The parent's folder is tried instead.

A folder is read again after about a minute, since shells and long-running tools change theirs, and looked into again only if it changed. The app, once found, is kept: the terminal quitting later doesn't change where the process came from.

Folder, worktree and app names can hold anything, so control and formatting characters are dropped and long names cut before they reach a notification or the terminal.

## Several processes

A compiler can be 37 processes. Each is weighted by footprint: one app or project holding 80% of the group speaks for it, one holding half is "mostly", and otherwise the text says "spread over N projects" (counting those with at least 5%, and only when at least half is known) or leaves the part out. Worktrees of one project count as one project. At most the 64 largest processes are read, and the rest count as unknown.

## In the notification

The origin goes beside the name, "test-runner (my-app, from Terminal) 40 GB", so a banner that cuts the text keeps the two together. Only the largest command-line group among the three apps listed is explained, and only if it is the top app or at least a quarter of its size. A smaller group never stands in for one with no known origin. The first sentence loses "which is why things feel slow" to make room, and messages without an origin are unchanged.

## What gets no origin

Grouping counts any executable inside an app bundle as that app, so framework Python, Xcode's toolchain and command-line tools shipped inside apps are app groups, not command-line groups, and get no origin. Grouping is unchanged here because it also identifies the top app for the repeat rule and history.

## Cost and permissions

Origins are looked up only for command-line groups among the five on show, and only while the menu is open or memory isn't calm; `rochectl memory` does it for the groups it prints. What is read about a process is kept, keyed by pid and start time. On 2026-12-26 (macOS 27.2, release build, about 480 processes, five groups of 71 processes) the first lookup took 3 ms and a repeat under 1 ms.

Finding a project root only asks whether marker files exist and reads the first kilobyte of a `.git` file. Folders that would prompt without Full Disk Access ([permissions](permissions.md)), cloud folders, other volumes ([bucketing](bucketing.md#ignored-folders)) and network shares aren't read: only a worktree path names a project there. Placeholder files aren't fetched. It all runs on the `Monitor` actor, never the main actor.

That is not a promise that nothing can block. `PROC_PIDVNODEPATHINFO` itself may ask a dead network share for a working directory's attributes. The stall watcher ([self-recovery](self-recovery.md)) is the backstop: if sampling stops for 5 minutes, Roche relaunches.

## Not part of detection

The engine carries origins beside the app sample and copies them into alerts. They don't change grouping, the repeat rule, replay or backtest. They're an optional field in the stored alert, so older alerts decode and older builds ignore it.

## No new actions

Revealing the project folder in Finder doesn't free memory, and a fourth button would crowd out the three that do something, so the actions are unchanged. Roche never offers to stop the process, or to quit the app that only started it.

Revisit if alerts often come with no origin, or name a project or app you don't recognise.
