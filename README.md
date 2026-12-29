<img src="Resources/AppIcon.png" alt="" width="84" align="right">

# Mac Easy Snapshot

Take a screenshot and paste it immediately with **⌘V**. A slim gray shelf keeps your screenshots on the right edge of your main display, ready to drag into a chat, a document, or a Finder folder. Your Desktop stays clear. Thumbnails, hover previews, pasted images, and dragged files retain their color.

**macOS 14 or later** · Swift and AppKit · Apple silicon and Intel · No third-party dependencies

## Install

Download the universal ZIP from the [latest release](https://github.com/snoaper/Mac-Easy-Snapshot/releases/latest), unzip it, and double-click **Install.command**. The installer puts the app in your Applications folder and starts it at login. Opening **Mac Easy Snapshot.app** directly works for a single session.

The download is locally signed and has no Apple notarization. If your Mac blocks downloaded apps, you can build it locally with the Xcode Command Line Tools installed.

```sh
git clone https://github.com/snoaper/Mac-Easy-Snapshot.git
cd Mac-Easy-Snapshot
./Scripts/install.sh
```

## Use the shelf

| Action | Result |
| --- | --- |
| **⇧⌘4** | Select an area. Press Space before clicking to capture a window. |
| **⇧⌘3** | Capture each display. The shelf keeps both files on a dual-display Mac and copies the main display image. |
| **⇧⌘5** | Open the macOS Screenshot toolbar. |
| Hover over a thumbnail | See a larger color preview with the capture time and pixel dimensions. |
| Click a thumbnail | Copy the full-size image again. |
| Drag a thumbnail | Drop a file copy into any app that accepts image files. The original stays on the shelf. |
| Right-click a thumbnail | Copy, open, reveal in Finder, or move that screenshot to the Trash. |
| Scroll | Browse earlier screenshots, newest first. |
| **Delete all** | Confirm to move the listed screenshots to the Trash. Copies you made elsewhere stay put. |
| **Hide** | Hide the whole strip. Capturing and copying continue. Click the camera in the menu bar to bring it back. |
| Press and hold the shelf or the menu bar camera for half a second | Open **Shelf Settings**. Moving a thumbnail starts a drag as usual. |

## Full-screen settings

The shelf is about 1.5 cm wide and follows the primary display. A full-screen app on another display leaves it alone.

- **Let Apps Cover the Shelf** is the default. A full-screen app or a window filling the desktop takes priority. Each new screenshot brings the shelf forward for 10 seconds. Click the menu bar camera to bring it back on demand. A drag can finish before the shelf steps aside. The eye button keeps it hidden until you explicitly show it.
- **Fill Beside the Shelf** keeps the shelf visible. For a supported full-screen app, Mac Easy Snapshot exits its native full-screen Space and expands the desktop window to the left edge of the shelf. The menu bar and Dock keep their normal desktop behavior. This mode requires **System Settings → Privacy & Security → Accessibility → Mac Easy Snapshot**. If an app cannot be resized or permission is missing, the shelf uses the timed reveal instead.

**Reveal at Right Edge** is off by default. To turn it on, press and hold the shelf or the menu bar camera for half a second. With **Let Apps Cover the Shelf** selected, click **Reveal at Right Edge**. When an app covers the shelf, pause the pointer at the far right where the shelf normally sits. It stays open while you browse, use a menu, or drag an image. Move away and it tucks back after a short pause. A new screenshot still gets its full 10 seconds. The eye button disables edge reveal until you show the shelf again.

Press and hold the shelf or camera to switch modes. You can also right-click the camera and choose **Shelf Settings**. The choice is saved across launches. The app leaves Split View intact. **Keep Smaller Windows Clear** in the camera menu controls ordinary windows separately. Hiding or quitting restores adjusted windows that you have not moved or resized.

### Screenshot shortcuts and window snapping

Press and hold the shelf or the menu-bar camera to open **Shelf Settings → Screenshot Shortcuts**. Click an action, press a shortcut containing Command, Option or Control, then choose Save. The initial values are the native macOS combinations; area capture also supports pressing Space to capture a window. Custom shortcuts are additional global aliases for the native screenshot actions, so the original system shortcuts continue working. They require Accessibility permission and assume the native screenshot shortcuts have not been changed in macOS System Settings. **Reset to macOS Defaults** removes the aliases. Conflicting global registrations or duplicate screenshot shortcuts are rejected; app-specific shortcuts can still conflict.

In **Fill Beside the Shelf**, drag a normal window toward the shelf’s inside edge to see a right-half tile preview. Release while the preview is visible to tile the window in the available desktop next to the shelf. Move away to cancel. This requires Accessibility and a resizable window; Split View and native full-screen windows are left alone by this drag action. At the physical screen edge, normal macOS tiling takes priority. The shelf does not auto-reveal over an external window drag.

## Files and privacy

- The app sets the standard macOS screenshot destination to `~/Pictures/Screenshot Shelf` and turns off the floating screenshot thumbnail while it runs. The menu bar camera opens this folder. Quitting restores the previous settings and respects changes you made in the system toolbar.
- The shelf watches that directory for images tagged by macOS as screenshots. Existing files are loaded on launch without replacing your clipboard. The app writes image data to the clipboard and never reads the contents of your clipboard.
- Standard saved screenshots appear on the shelf. Holding **Control** with a screenshot shortcut tells macOS to send the image directly to the clipboard without creating a file. Those captures stay clipboard-only.
- Screen recordings can share the screenshot destination. The shelf ignores video files and untagged images. If you change destinations in the system toolbar, choose **Restore Screenshot Capture** from the camera menu to resume.
- No screen recording permission, online account, telemetry, or network access is needed. Custom screenshot shortcuts require Accessibility permission to invoke the native macOS capture action. The program does not upload screenshots.
- The installer adds a per-user login item at `~/Library/LaunchAgents/uk.snoaper.screenshot-shelf.plist`. **Quit Mac Easy Snapshot** stops it until next login or manual launch.

## Uninstall

Double-click **Uninstall.command** in the release folder, or run `./Scripts/install.sh --uninstall` from the source directory. The app and login item are removed. Your screenshots remain in the Pictures folder.

## Development

Run from the root of the repository on a Mac with a graphical login.

```sh
./Scripts/test.sh                  # Isolated fixtures, private test clipboard
./Scripts/build.sh                 # Native build in .build/
./Scripts/build.sh --universal     # Apple silicon and Intel
./Scripts/package.sh               # Package the existing universal build
```

The tests cover both full-screen modes, right-edge activation, reveal timing, window geometry, preference restoration, file detection, color previews, full-size clipboard copies, incomplete writes, rename handling, safe deletion, native file URLs, scrolling, and a 5,000-item shelf. They use their own settings domain and never change your screenshot destination.
