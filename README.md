# Formation — menu bar window manager

## Install on this Mac (one time)
1. Open Terminal in this folder and run:  `./build.sh`
   (If Apple's Command Line Tools aren't installed, the script starts that installer; run it again after.)
   The first build creates a self-signed "Formation Signing" certificate in your login keychain;
   macOS may ask for your password to trust it, and ask to let codesign use the key (click Always Allow).
2. Allow Formation in System Settings > Privacy & Security > Accessibility.

## Other Macs
Copy `build/Formation.zip` and `install-on-this-mac.command` to the other Mac, double-click the .command
(first time: right-click > Open, or allow it under Privacy & Security), then grant Accessibility.
Or copy this whole folder over and run build.sh there (it creates the signing certificate on that Mac too).

## Use
Click a window, then click the menu bar icon and pick a zone. Every column has Top / Bottom variants.
Workspaces > Save Current Arrangement snapshots every visible window; Restore puts them back
(launching apps that aren't running, if that option is on). Export/Import moves workspaces between Macs.
Layouts are stored as screen fractions, so they adapt to whatever monitor each Mac has.

## Notes
- Builds are signed with the "Formation Signing" certificate, so the Accessibility grant survives rebuilds.
  If that certificate is missing, build.sh falls back to an ad hoc signature and macOS silently drops the
  grant after each rebuild: remove Formation from the Accessibility list and add it again.
- Apps installed from Formation.zip on another Mac carry the same signature, so their grant persists too.
- Restore only sees windows on the current Space and skips minimized windows.
