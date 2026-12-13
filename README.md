# Formation — menu bar window manager

## Install on this Mac (one time)
1. Unzip, open Terminal, and run:  `bash ~/Downloads/Formation/build.sh`
   (If Apple's Command Line Tools aren't installed, the script starts that installer; run it again after.)
2. Allow Formation in System Settings > Privacy & Security > Accessibility.

## Other Macs
Copy `build/Formation.zip` and `install-on-this-mac.command` to the other Mac, double-click the .command
(first time: right-click > Open, or allow it under Privacy & Security), then grant Accessibility.
Or copy this whole folder over and run build.sh there.

## Use
Click a window, then click the menu bar icon and pick a zone. Every column has Top / Bottom variants.
Workspaces > Save Current Arrangement snapshots every visible window; Restore puts them back
(launching apps that aren't running, if that option is on). Export/Import moves workspaces between Macs.
Layouts are stored as screen fractions, so they adapt to whatever monitor each Mac has.

## Notes
- After a rebuild, macOS may silently ignore the old Accessibility grant: remove Formation there and add it again.
- Restore only sees windows on the current Space and skips minimized windows.
