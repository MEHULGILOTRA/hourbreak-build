# HourBreak 1.2.1

A personal macOS menu-bar app: after **60 minutes of continuous use**, the screen goes dark for **one minute**.

Press **Ctrl+Option+Cmd+B** during the dark minute to return early, or wait 60 seconds.

## What changed in 1.2.1

- **Test break now (10 s) lasts 10 seconds.** It ran the full minute.
- **Start at login is a real login item** (System Settings > General > Login
  Items) instead of a LaunchAgent. The 1.2.0 LaunchAgent started a second
  copy of the app on first launch, quit the app when turned off, and came
  back on every launch. Turning it off now stays off.
- A failed shortcut registration is logged, and the log keeps one older file
  (`hourbreak.log.1`) instead of deleting history.

## What changed in 1.2.0

- **The app now sets up its own login item.** A drag-and-drop install used to
  leave nothing to start the app after a restart, so the break never came.
  The app writes a per-user LaunchAgent the first time it runs. Menu:
  **Start at login** shows and toggles it.
- **A missed wake notification can no longer stop the timer for good.** Sleep,
  display-sleep and lock arrive as pairs of notifications; if the "wake" half
  never arrives, the old build stayed suspended forever. Now, real input more
  than 30 seconds after the disruption clears that stale state.
- **Every start, tick, break and reset is logged** to
  `~/laptop-monitor/data/hourbreak.log` (rotates at about 500 KB), and
  **Copy diagnostics** puts the recent log and current state on the clipboard
  so one message is enough to see what happened.
- **Test break now (10 s)** proves the dark minute immediately, without
  waiting an hour.

## What counts as a break

- **5 minutes without keyboard, mouse or trackpad input** resets the timer. Returning starts a new full hour, not the leftover minute from the previous session.
- Locking the Mac, changing to an inactive login session, display sleep or system sleep resets it too. Even a short lock/sleep starts fresh.
- Brief pauses under 5 minutes stay part of the same session.
- If the hour becomes due while there is no input, the blackout waits for activity. If inactivity reaches 5 minutes, that pending break is discarded and the timer resets.
- The dark minute itself is not counted toward the next hour. Returning early also starts a fresh hour.
- Quitting/relaunching starts a new hour. No old usage is saved.

**Limit:** this estimates continuous use from input activity and Mac sleep/lock signals. It cannot tell whether you are looking at the screen. Reading or watching video without any input for 5 minutes counts as a break too. Move the pointer occasionally to keep that session active, or lock the Mac when leaving for an immediate reset.

## Unchanged

- Half-moon menu-bar icon; no Dock icon.
- A 60-second countdown on every connected display.
- Ctrl+Option+Cmd+B is registered only during the dark minute.
- Menu: remaining continuous-use minutes, Take a Break Now, Quit.
- No network connection needed by the app.

## Install or update

On this repository page choose **Code > Download ZIP**. Use the new ZIP, not a copy saved before this update. Extract it in Finder, open Terminal, type `cd ` (including the space), drag the extracted folder into Terminal and press Return. Then run:

```sh
bash src/install.sh
```

The installer builds the app with Xcode Command Line Tools, runs the timer regression tests, stops the old HourBreak, replaces `/Applications/HourBreak.app`, and starts it with the login setup. Build/test failures stop installation before the old app is changed.

The output should include `HourBreak timer tests passed (11 scenarios).`

Or download the disk image from the latest release, drag HourBreak to Applications and open it once.

To run the timing tests separately:

```sh
./src/HourBreak.app/Contents/MacOS/HourBreak --test
```

The tests cover the hour boundary, a 59-minute session followed by a real idle break, brief pauses, lock/sleep reset, a suspended process, excluding the dark minute, launch without activity, invalid idle data, and the stale-suspension clear.

## Remove

```sh
bash src/uninstall.sh
```
