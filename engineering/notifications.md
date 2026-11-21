# Notifications from the ad hoc signed bundle

## 2026-11-21, macOS 27.2.1 (26B131)

`requestAuthorization` fails at once with `UNErrorDomain` code 1, "Notifications are not allowed for this application", and no permission prompt appears. Checked so far:

- Bundle identifier is `me.jacksonferguson.roche` in `Info.plist` and in the signature (`codesign -dv`: `Identifier=me.jacksonferguson.roche`, `Signature=adhoc`, no team).
- Same result from `build/Roche.app` and from `~/Applications/Roche.app` (`just install`).
- `usernoted` accepts the connection ("Added modern connection for me.jacksonferguson.roche") and logs no reason for the refusal.
- Roche has no entry in `~/Library/Preferences/com.apple.ncprefs.plist`.

Was still to check, which needed the user: whether Roche is listed in System Settings › Notifications and whether allowing it there fixes the error. Until notifications work, the menu shows a notice with a button to that pane, and alerts still appear in the menu's recent alerts and in `rochectl alerts`.

## Resolved 2026-11-21

The user turned on notifications for Roche in System Settings › Notifications, where it was listed. After a relaunch, `requestAuthorization` returned `granted=true` (status 2, authorized), and alerts from `rochectl replay --post` were logged by `usernoted` as delivered and presented. So the ad hoc signed bundle can post notifications; on this Mac the permission had to be granted in System Settings because no prompt appeared. If a fresh install shows the "Notifications are off" notice, its **Turn On…** button opens that pane.
