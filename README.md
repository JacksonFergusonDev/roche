# Roche

Roche lives in your Mac's menu bar and warns you before things grind to a halt. When your Mac starts swapping heavily, it tells you which apps are using the memory and lets you quit the worst one. When your disk is filling up, it tells you how long you have left and which folders grew, long before macOS says anything.

Roche is in early development. See [SPEC.md](SPEC.md) for the plan and [PROGRESS.md](PROGRESS.md) for where it stands.

## Development

You need Xcode or the Swift 6 command line tools, plus [just](https://github.com/casey/just), [uv](https://github.com/astral-sh/uv) and [prek](https://github.com/j178/prek).

```bash
prek install
just sync
just test
just install
```

`just` lists every command.
