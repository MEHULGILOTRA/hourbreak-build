HourBreak 1.2.1 for Intel Macs, macOS 13 or later

INSTALL
Drag HourBreak.app to Applications, then open it from Applications.
Look for the half-circle icon in the menu bar. There is no Dock icon.
The app is ad-hoc signed, not Apple-notarized. macOS may require you to
approve this app in System Settings > Privacy & Security after first launch.
Do not disable Gatekeeper globally.

USE
After 60 minutes of continuous use, a black overlay displays a 60-second
countdown. This does not put the Mac to sleep or change lock settings.
Press Control + Option + Command + B to end the break early.
Menu > Test break now (10 s) proves it immediately without waiting an hour.
Menu > Copy diagnostics copies the recent log and current state.
Menu > Start at login shows whether the login item is set up.

LOGIN
On first launch the app adds itself to Login Items (System Settings >
General > Login Items), so it starts in the background after every
restart. No administrator rights are used. Turn it off from the menu:
Start at login. It stays off until you turn it back on.

LOG
~/laptop-monitor/data/hourbreak.log records start, one line a minute,
each break and each reset. It rotates at about 500 KB.

SOURCE
Private personal build of pranjulgilotra-del/hourbreak-personal.
Application source and Info.plist are unchanged apart from this build.
Build and package verification is separate from real-device acceptance.
