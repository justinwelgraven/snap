# Snap

A tiny menu bar app for macOS that snaps windows with the keyboard, the way Windows 11 does.

It works like Windows 11's Win + arrow keys, using **⌥⌘ + arrows**:

| Shortcut | What happens |
| --- | --- |
| ⌥⌘← / ⌥⌘→ | Snap to the left / right half. Press again to move to the next screen (or the other half if you have one screen). From the opposite half, it goes back to its original size, on the screen it's on now. From a quarter, it moves to the quarter on that side. |
| ⌥⌘↑ | From a half: top quarter on that side. From a bottom quarter: back to the half. From a top quarter or a normal window: maximize. When already maximized: move to the screen above, if you have one. |
| ⌥⌘↓ | From a half: bottom quarter on that side. From a top quarter: back to the half. From maximized: back to its original size. From a bottom quarter or a normal window: minimize. |
| ⌥⌘⇧ + arrow | Move the window to the next screen in that direction, like Win + Shift + arrow. A snapped or maximized window keeps its position; others keep their relative size and place. |

So ⌥⌘← then ⌥⌘↑ gives you the top-left quarter. Maximize fills the screen without going into full-screen mode.

## Docked Apps

Snap can open other apps for you when you plug into a dock or external display (for example mouse, scrolling or keyboard tools that you only need with external hardware).

In the Snap menu, choose **Docked Apps → Add App…** and pick the apps. From then on, when an external display connects, Snap opens any of them that aren't running yet. With **Quit Them When Undocked** on (the default), Snap quits them again when the last external display is unplugged. **Open Them Now** opens them straight away.

**Arrange Windows When Docking** (on by default) keeps your window layout for the external display. While it's connected, Snap notes where every window is, every few seconds. When you unplug it, Snap makes every window fill the laptop screen (not full-screen mode) and minimizes it to the Dock, so it opens full-size when you click it. When you plug the display back in, Snap brings those windows back and puts every window in the half or quarter it was in. Minimized and full-screen windows are left alone.

**Natural Scrolling Off When Docked** turns macOS's natural scrolling off while an external display is connected (for a mouse wheel) and back on when it isn't (for the trackpad). This is better than reversing the mouse with a utility, which confuses plugins that read the system setting, such as FabFilter's.

Turn on **Open at Login** so Snap is running when you dock.

## Install

1. Download **[Snap.zip](https://github.com/justinwelgraven/snap/releases/latest/download/Snap.zip)**, unzip it and move **Snap.app** to Applications.
2. Open it. macOS will say it can't verify the developer (Snap isn't notarized by Apple). Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.
3. Let Snap move windows:
   - **macOS 27.3 and later:** System Settings → Privacy & Security → **System & App Protection Override** → add Snap.
   - **Earlier macOS:** System Settings → Privacy & Security → **Accessibility** → turn on Snap.
4. Optional: click the Snap icon in the menu bar and choose **Open at Login**.

Snap checks for updates once a day and offers to install them. You can also choose **Check for Updates…** from the Snap menu.

Heads-up: ⌥⌘←/→ also switches tabs in Chrome and some editors. While Snap is running, it takes over those keys.

## Releasing a new version

Every push to `main` builds, signs and publishes a new version (`1.0.<build number>`), and installed copies update themselves. Changes that only touch `.md` files are skipped. To re-release without code changes, go to **Actions → Release → Run workflow**.

The workflow needs three repository secrets: `SIGNING_CERT_P12`, `SIGNING_CERT_PASSWORD` and `SPARKLE_PRIVATE_KEY`.

## Building locally

```bash
scripts/test.sh           # runs the tests
scripts/build.sh          # creates build/Snap.app (ad hoc signed)
```

Needs Xcode Command Line Tools (`xcode-select --install`). Pushing a branch other than `main` tests and builds it on GitHub without releasing it.
