# Permissions without prompts

You kept seeing "Roche would like to access…" prompts, one after another, and allowing them didn't stop new ones. Two causes:

1. **Ad hoc signing.** macOS remembers a permission by the app's signature. An ad hoc signature is a hash of the build (`designated => cdhash …`), so every rebuild was a new app to macOS, and every grant, Full Disk Access included, was lost on the next `just install`.
2. **Walking guarded folders.** Folder sizing read `~/Downloads`, `~/Documents`, other apps' containers and so on, each of which prompts separately.

## Decisions

- **A stable local signing identity.** `just signing` creates a self-signed "Roche Local Signing" code signing certificate in the login keychain, and `scripts/bundle.py` signs with it when present (ad hoc otherwise, with a warning). The designated requirement becomes the bundle identifier plus that certificate, so grants survive rebuilds. A Developer ID would do the same but needs a paid account; this is for building on your own Mac. Anything that can use the key could sign code that macOS treats as Roche and that inherits its permissions, which is the same trade-off as any development certificate in a login keychain.
- **One permission, asked for once.** A setup window on first launch asks for notifications, Full Disk Access and open at login together, and rechecks every 2 seconds so each row turns green when granted. It's reachable later from Settings › General and from the Disk tab. Full Disk Access covers every guarded folder, so it replaces a string of separate prompts.
- **No access, no prompts.** Without Full Disk Access, Roche never reads the folders that prompt: Desktop, Documents, Downloads, Pictures, Music, `~/Library/Containers` and `~/Library/Group Containers` (`FolderAccess`). They aren't sized, walks don't enter them, and watchlist `*` patterns aren't expanded inside them. The Disk tab says what is skipped and links to setup.
- **Checking for access is silent.** Roche checks for Full Disk Access by opening the privacy databases, the system one (`/Library/Application Support/com.apple.TCC/TCC.db`) first and then the per-user one, which are denied without a prompt when access is off. The current macOS has no per-user database, so the first version, which only tried that one, reported "not granted" even with access. The attributor rechecks every pass, so granting access takes effect within a minute without a restart.

## Verified

2026-11-22, macOS 27.2 (Darwin 27.2.0): after `just signing`, the designated requirement is `identifier "me.jacksonferguson.roche" and certificate leaf = H"…"`. Full Disk Access granted once stayed granted across three rebuilds with different cdhashes (tccd answered `authValue=2` each time), and Roche sized `~/Library/Containers` folders with no prompt.

A grant made while an older ad hoc entry for Roche existed was refused a few seconds later: tccd checked the old entry's cdhash requirement, failed it, and recorded a denial. Removing Roche from the Full Disk Access list and adding it again cleared it. Anyone moving from an ad hoc build may need to do the same once.
