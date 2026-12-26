# Roche

Roche lives in your Mac's menu bar and warns you before things grind to a halt.

- **When your Mac starts swapping heavily**, you get one notification naming the apps using the most memory and how much each grew, with a button to quit the biggest one. For command-line tools such as compilers and test runs, it also says which project they're working in and which app you started them from, when it can tell.
- **When your disk is filling up**, you get a warning based on how fast free space is falling, such as "Your disk will be full in about 40 minutes", naming the folders that grew. It comes well before macOS says anything.

Roche keeps a compact history, so it can tell you what changed, not only what is big. It stays out of the way, and it never quits, deletes or changes anything unless you click a button.

The name comes from the Roche limit, the distance at which a body gets pulled apart. Roche's job is to tell you before you cross it.

## Install

You need macOS 15 or later, the Swift 6 command line tools (or Xcode), [just](https://github.com/casey/just) and [uv](https://github.com/astral-sh/uv).

```bash
brew install just uv
```

```bash
git clone https://github.com/JacksonFergusonDev/roche.git
```

```bash
cd roche && just signing
```

`just signing` creates a signing certificate on your Mac, once. macOS remembers permissions by an app's signature, so without it every rebuild looks like a new app and you'd have to allow Roche again. It asks for your login password once so builds can use the key without asking each time. If builds still ask, run `just signing` again.

```bash
just install
```

`just install` builds Roche, copies it to `~/Applications/Roche.app` and opens it. A gauge icon appears in the menu bar.

## First launch

A setup window asks for everything Roche needs in one place, so you aren't interrupted by prompts later:

1. **Notifications**, so Roche can warn you. Without them it can only warn you in its menu.
2. **Full Disk Access**, so Roche can see which folders are growing, including Downloads, Documents and app data. It reads folder sizes only, never what's in your files. Turn on Roche in the list that opens; if it isn't there, drag it in from the Finder window the setup opens. If Roche was already in the list from a build made before `just signing`, remove it with the minus button and add it again, or macOS keeps refusing the old entry. Without it, Roche skips those folders and still warns you about memory and free space.
3. **Open at login**, so Roche keeps watching after you restart.

You can reopen the window from Settings › General › Permissions.

## Using Roche

Click the menu bar icon to see:

- **Overview**: memory pressure and swap traffic now, your top five apps by memory with how much they grew in the last hour, free disk space and when it will run out if it's falling, the folders that grew most in the last 3 hours, and recent alerts.
- **Memory**: pressure, swap and compressed memory in detail, with a Quit button next to each app.
- **Disk**: free space with and without purgeable space, a graph of the last 6 hours, local Time Machine snapshots, and growing folders you can reveal in Finder. Expand **Caches and tool storage** to see the largest recently measured caches and copy review and cleanup commands for Terminal. Add a quiet Cargo worktree’s `target` folder under Settings › Disk to measure it before your next build.

The icon shows a low needle when all is well, a middle needle when memory pressure is up, and a full needle when an alert is active.

Notification buttons:

| Alert | Buttons |
| --- | --- |
| Short on memory | **Quit** the top app (the same as choosing Quit in that app, so it can ask to save), or **Open Activity Monitor** when the top user is a background process, **Show details**, **Snooze 1 hour** |
| Disk filling | **Reveal** the folder that grew most, **Show details**, **Snooze 1 hour** |

Roche sends one notification per episode. It reminds you if swapping goes on for 15 minutes or a different app becomes the biggest, and for the disk when the time left halves or free space drops past a lower floor.

### Settings

- **General**: open at login, which activity monitor to open (NeoHtop or Activity Monitor), and a button that sends test notifications describing your Mac right now.
- **Memory**: how much swap traffic counts as heavy (40 MB/s by default), over what window, and how long things must be calm to end an episode.
- **Disk**: how far ahead to warn (2 hours, when less than 25% is free), the urgent warning (20 minutes), the free space floor (the larger of 10 GB and 5% of the disk), and the folders Roche checks every hour.

## rochectl

`rochectl` is a command-line companion for looking under the hood. Run it with `just ctl <command>` from the repository, or build it with `swift build -c release --product rochectl`. Every command accepts `--json`.

| Command | What it shows |
| --- | --- |
| `rochectl sample` | One live reading of memory, top apps and disk |
| `rochectl doctor` | Whether Roche can see what it should, and what to do if not. Exits with status 1 when there's a problem |
| `rochectl status` | What the app has recorded: latest samples, detector states, the disk forecast |
| `rochectl memory --top 10` | Apps by memory, with growth over 15 and 60 minutes |
| `rochectl disk --window 3h` | Free space history, forecast, folder growth and measured caches |
| `rochectl alerts --since 24h` | Alerts Roche raised |
| `rochectl size <path>` | Measure a folder (add `--compare-du` to check against `du`) |
| `rochectl record --duration 10m --out <file>` | Save raw samples to a file |
| `rochectl replay <file>` | Show the alerts Roche would raise for recorded samples |
| `rochectl backtest` | Replay your recorded history and score the alerts, optionally with other thresholds |
| `rochectl prune`, `rochectl db-path` | Database upkeep and location |

## Privacy

Everything stays on your Mac. Roche makes no network connections. Its history lives in `~/Library/Application Support/Roche/roche.sqlite` and is trimmed automatically: detailed memory samples for 48 hours, app and disk samples for 14 days, folder sizes for 90 days and hourly summaries for a year.

## Uninstall

```bash
just uninstall
```

This quits Roche and removes the app. To also remove its history, delete `~/Library/Application Support/Roche`.

## Development

[SPEC.md](SPEC.md) is the build plan, [PROGRESS.md](PROGRESS.md) says where things stand, and [engineering/](engineering/README.md) holds decisions and notes. [AGENTS.md](AGENTS.md) describes how to work in this repository.

You also need [prek](https://github.com/j178/prek) for the Git hooks.

```bash
prek install
```

```bash
just sync
```

```bash
just test
```

`just` lists every command. `just run` builds and opens a development copy, and `just logs` streams Roche's log.
