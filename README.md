# Formation — menu bar window manager

## Install

Any Mac: follow [INSTALL.md](INSTALL.md) (download the latest release; it updates itself after that).

## Build on the Mac mini (development only)
1. Open Terminal in this folder and run:  `./build.sh`
   (If Apple's Command Line Tools aren't installed, the script starts that installer; run it again after.)
   The first build creates a self-signed "Formation Signing" certificate in your login keychain;
   macOS may ask for your password to trust it, and ask to let codesign use the key (click Always Allow).
2. Allow Formation in System Settings > Privacy & Security > Accessibility.

## Releases and updates
- GitHub Actions builds every pull request (test build, attached to the run) and publishes a Release for
  each tag `vX.Y.Z`. The tag must equal `CFBundleShortVersionString` in Info.plist.
- To release: bump the version in Info.plist, merge to main, then either push tag `vX.Y.Z` or run the
  "Build and release" workflow on main with "release" ticked (it creates the tag).
- Releases are signed with the Mac mini's "Formation Signing" certificate, stored as repo secrets
  `FORMATION_P12_BASE64` and `FORMATION_P12_PASSWORD`. One certificate signs every build, so the
  Accessibility grant survives updates. Don't create new certificates on other Macs.
- The app checks `releases/latest` at launch and daily, verifies the download carries the same signature
  as the running app, replaces itself in place and relaunches. The repo must be public for this to work.

## Use
Click a window, then left-click the menu bar icon to open the panel. The header shows which window will move.
- Preset tiles: click a section to snap. Clicking near the top or bottom of a full-height section snaps to that half.
- Grid (12 × 6): drag across cells for any rectangle; a single click takes that column at full height.
- Workspaces: click a thumbnail to restore it; the last tile saves the current arrangement.
- Undo puts the last moved windows back. The panel stays open until you click the icon, × or press Esc
  (Settings › Close panel after snapping changes that).
Right-click the icon for workspace management (overwrite, delete, export, import), settings, updates and Quit.
Layouts are stored as screen fractions, so they adapt to whatever monitor each Mac has.

## Notes
- Builds are signed with the "Formation Signing" certificate, so the Accessibility grant survives rebuilds.
  If that certificate is missing, build.sh falls back to an ad hoc signature and macOS silently drops the
  grant after each rebuild: remove Formation from the Accessibility list and add it again.
- Apps installed from Formation.zip on another Mac carry the same signature, so their grant persists too.
- Restore only sees windows on the current Space and skips minimized windows.
