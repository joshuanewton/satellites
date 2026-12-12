# Keep a headless Mac running

## The problem

A Mac that runs agents builds and tests the app all day, often with no screen
and no person in front of it. macOS expects both, and small defaults then
stop all work: a lock screen, a stack of simulator crash dialogs, a restart.

## What to do

| What to do | Why |
|---|---|
| Stop the screen saver starting | A fresh macOS starts it after 20 minutes, with "require password" at once. One headless Mac locked itself 25 minutes after each login, and GUI automation and browser tools then saw only the wallpaper. |
| Turn crash dialogs off | Simulator crashes stack up "quit unexpectedly" dialogs: 29 of them in 45 minutes, in one case. |
| Use Ethernet, not Wi-Fi | A Wi-Fi drop cuts remote access to the Mac. |
| Look for dialogs first | A pending password or permission dialog hung every simulator for two hours at low load. |
| Plan for a restart with FileVault on | After a restart, nothing of yours runs until someone unlocks the disk and logs in. |
| Grant privacy permissions again after a move | Permissions (Full Disk Access, iCloud Drive, Accessibility) do not move to a new Mac with Migration Assistant. |

## How to set it up

Turn the screen saver off (no password needed), and check it again after each
macOS update or Mac move:

```sh
defaults -currentHost write com.apple.screensaver idleTime -int 0
```

Turn crash dialogs off. The reports still go to
`~/Library/Logs/DiagnosticReports`:

```sh
defaults write com.apple.CrashReporter DialogType none
defaults write com.apple.CrashReporter UseUNC 1
defaults -currentHost write com.apple.CrashReporter DialogType none
```

`DialogType none` alone still let a simulator crash dialog through in one
case. The three lines together stopped them.

Stop the Mac sleeping with `sudo pmset -a sleep 0 displaysleep 0` (as an
administrator), and run jobs under `caffeinate -ims`.

After a restart with FileVault on:

1. Someone must unlock the disk: at the Mac, or over SSH if your macOS version
   and network allow it.
2. Someone must log in to the user account. LaunchAgents start only then.
3. Check that the Satellites LaunchAgents are loaded: `satellites status`.

## Pitfalls

- **Never let an agent answer a password or permission dialog.** Only a person
  does that. While one dialog is open, macOS also holds back new permission
  checks, so other tools hang too.
- **Give a permission to the one tool that needs it, never to a shell.**
  After a move to a new Mac, a LaunchAgent lost write access to iCloud Drive.
  A shell with Full Disk Access would "fix" that, but then every command that
  an agent runs in that shell gets Full Disk Access too. Check each
  LaunchAgent's log after a move.
- **Do not read protected folders from an agent shell** (iCloud Drive, other
  apps' data). macOS shows a permission dialog for the agent's binary, and the
  command hangs until someone answers.
- **Two Macs with the same LaunchAgents run every scheduled job twice.** After a
  move, shut down or log out of the old Mac.
- **Do not restart the Mac to "fix" a slow moment.** Wait for a build to finish
  first. A restart with FileVault on needs a person.
