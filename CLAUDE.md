# Formation — v2 build brief

Formation is a personal macOS menu bar window manager (Swift, AppKit, single file, no Xcode project).
Primary display: Samsung Odyssey G91F, 49", 5120×1440 (32:9), "More Space" scaling, Mac mini (Apple Silicon).
It must also run on the owner's other Macs (Apple Silicon and Intel, macOS 13+), so all layouts are
stored as fractions of a screen's visible area, never pixels.

The owner is an executive, not a developer. Report outcomes and decisions in plain terms; don't narrate code.

## Build and test loop

- Build/install: `bash build.sh` (universal binary, ad-hoc signed, installs to /Applications, makes build/Formation.zip).
- Source: `Sources/Formation.swift`, compiled with `swiftc -parse-as-library`. Keep it one file unless it passes ~1,500 lines.
- After every change: build, fix all errors and warnings, relaunch, and confirm the menu bar icon appears.
- Accessibility: each rebuild changes the ad-hoc signature, and macOS may silently keep a stale grant. If snapping
  stops working after a rebuild, tell the owner to remove Formation from Privacy & Security > Accessibility and add it again.
- v1 (current code) is a working text-menu version. Keep its window-moving, workspace and settings logic; replace the UI.

## v2 scope

### 1. Panel replaces the menu
- Left-click the menu bar icon: toggle a floating panel (NSPanel, `.nonactivatingPanel`, floating level, joins all Spaces).
  It must not steal focus: the owner clicks app windows while it stays open.
- Right-click the icon: short text menu with Settings, Workspaces management (overwrite/delete/export/import), Quit.
- Header line: "Moving: <App> — <window title>". Update it live when the frontmost app or focused window changes
  (NSWorkspace didActivateApplication + AX focused-window observer). The target is always the most recently focused
  window that isn't Formation's.

### 2. Stay-open behavior (trial — owner may revert)
- Default: panel stays open after a snap so several windows can be placed in a row.
- Close it by: clicking the menu bar icon again, the × button in the panel's corner, or Esc while the panel has focus.
- Settings toggle "Close panel after snapping" (default off) so reverting is a click, not a rebuild.
- Do not close on outside clicks (that's how the owner selects the next window).

### 3. Preset tiles (top row, four tiles)
Each tile is a 32:9 miniature showing its sections. Clicking a section inside a tile snaps the target window there.
Hover highlights the section under the pointer.
1. Halves: left 1/2, right 1/2
2. Thirds: left, center, right 1/3
3. Focus: 1/4 | 1/2 | 1/4
4. Focus, right split: 1/4 | 1/2 | right 1/4 split into top half and bottom half

### 4. Drag grid
- A 32:9 grid of 12 columns × 6 rows. Drag from one cell to another to select a rectangle; release to snap.
- 12 columns give halves, thirds, quarters, sixths (853 px on the G9) and twelfths. 6 rows give halves and thirds vertically.
- While dragging, show a readout: width in px and fraction (e.g. "1/6 · 853 px wide · top third").
- Single click on one cell is too small to be useful; treat a click without drag as that cell's whole column, full height.
- Apps with a minimum width will stop short of narrow zones; that's expected, not a bug.

### 5. Workspaces
- Below the grid: a thumbnail per saved workspace — a 32:9 miniature with each window's app icon
  (NSWorkspace.icon(forFile:) of the app bundle) drawn in its saved rectangle. Click to restore.
- Last tile: "Save current" (name prompt, as in v1).
- Keep v1 restore logic (title match, launch missing apps, retry placement after launch).

### 6. Undo
- Before any snap, fill or restore, record the affected windows' frames. "Undo" button in the panel puts them back
  (one level is enough).

### 7. Fill (phase 2 — build only after 1–6 work and the owner approves)
- Small "Fill" button on each preset tile: places several windows into all of that preset's sections at once.
- Window choice: the most recently used standard windows on the current screen, in front-to-back order
  (CGWindowListCopyWindowInfo order, matched to AX windows). The frontmost window goes into the largest section
  (center in Focus presets), the rest fill remaining sections left to right. Extra windows are left alone.
- Undo must cover a fill.

## Keep from v1
- Gap setting (none / 6 / 12 / 20 pt), Launch at Login (SMAppService), Accessibility prompt and settings link.
- AXEnhancedUserInterface workaround, size→position→size frame setting, multi-display (zones apply to the screen
  the window is on).
- Workspace JSON in ~/Library/Application Support/Formation/workspaces.json; export/import.

## Style
- Native look: system materials, SF Symbols, adapts to light/dark mode. Sentence case labels.
- Panel roughly 560 pt wide. No settings clutter in the panel itself.
