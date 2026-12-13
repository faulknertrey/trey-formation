# Installing Formation on another Mac

One time per Mac. After this, Formation updates itself.

1. Download **Formation.zip** from the latest release:
   https://github.com/faulknertrey/trey-formation/releases/latest
2. Double-click the zip, then drag **Formation** into your **Applications** folder.
3. Open Formation. macOS will say it can't verify the developer; click **Done** (not Move to Trash).
   Then open **System Settings › Privacy & Security**, scroll down, and click **Open Anyway** next to
   the Formation message. Confirm with your password or Touch ID.
4. When asked, allow Formation in **System Settings › Privacy & Security › Accessibility**.

That's it. Formation checks for updates when it starts and once a day, installs them, and shows
"Updated to x.y.z" next to its menu bar icon. To check right away, use **Check for updates…** in its menu.

**If Formation was built on this Mac before:** quit it and replace it with the downloaded copy using
the steps above, so this Mac uses the same signature as the releases. You don't need to run
`make-signing-cert.sh` or `build.sh` on this Mac again.
