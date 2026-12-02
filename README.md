# Snap

A tiny menu bar app for macOS that snaps windows with the keyboard.

| Shortcut | Result |
| --- | --- |
| ⌥⌘← | Left half, full height |
| ⌥⌘→ | Right half, full height |
| ⌥⌘↑ | Top quarter on the side the window is on |
| ⌥⌘↓ | Bottom quarter on the side the window is on |

So ⌥⌘← then ⌥⌘↑ gives you the top-left quarter. It works on whichever screen the window is on.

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

On GitHub, go to **Actions → Release → Run workflow** and enter the new version number (for example `1.0.1`). GitHub builds, signs and publishes it, and installed copies update themselves. Pushing a tag works too:

```bash
git tag v1.0.1
git push origin v1.0.1
```

The workflow needs three repository secrets: `SIGNING_CERT_P12`, `SIGNING_CERT_PASSWORD` and `SPARKLE_PRIVATE_KEY`.

## Building locally

```bash
scripts/build.sh          # creates build/Snap.app (ad hoc signed)
```

Needs Xcode Command Line Tools (`xcode-select --install`).
