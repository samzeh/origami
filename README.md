<img src="Resources/icon.png" alt="Origami" width="140" align="left" hspace="10">

<h3>Origami</h3>
<p>Add some whimsy to ⌘Q by watching your windows fold up and fly away</p>
<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/macOS-15%2B.svg?variant=secondary&logo=apple&size=sm&mode=dark">
    <img alt="macOS 15+" src="https://shieldcn.dev/badge/macOS-15%2B.svg?variant=secondary&logo=apple&size=sm&mode=light">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/Swift-Metal.svg?variant=secondary&logo=swift&size=sm&mode=dark">
    <img alt="Swift and Metal" src="https://shieldcn.dev/badge/Swift-Metal.svg?variant=secondary&logo=swift&size=sm&mode=light">
  </picture>
</p>

<br clear="left">

---

<p align="center">
  <a href="https://github.com/samzeh/origami/releases/latest/download/Origami.dmg"><b>Download</b></a> ·
  <a href="#how-it-works"><b>How it works</b></a> ·
  <a href="#faq"><b>FAQ</b></a>
</p>

**Origami is a macOS menu bar app that turns closing an app into origami.** When you press ⌘Q, or choose Quit in the Dock, the window creases, folds into a paper plane or a paper crane, and flies off your screen.

The paper is a picture of your actual window, so whatever was on screen ends up on the wings. The app underneath still quits the normal way.

<!-- Demo: drag a screen recording into this file on github.com and paste the link it gives you here. -->

---

## Installation

**Requirements:** macOS 15 Sequoia or later, on an Apple Silicon or Intel Mac.

### [Download for Mac](https://github.com/samzeh/origami/releases/latest/download/Origami.dmg)

1. Open the `.dmg` file, drag Origami to **Applications**, then open it.
2. Turn on both [permissions](#permissions).
3. Quit Origami from its menu and open it again.

The Origami icon appears in your menu bar. Press ⌘Q in any app to try it.

## Permissions

Both are in **System Settings → Privacy & Security**.

| Permission | Why |
|---|---|
| **Accessibility** | To notice when you press ⌘Q or choose Quit in the Dock. |
| **Screen Recording** | To take the picture of the window that gets folded. |

Pictures are only kept in memory while they fold. The app never saves them, and it never connects to the internet.

## How it works

1. You press ⌘Q or choose Quit in the Dock, and Origami catches it first.
2. It takes a picture of the window and lays it exactly on top of the real one.
3. It asks the app to quit, the same way ⌘Q normally would.
4. Once the real window is gone, the picture folds up and flies away.

If something goes wrong along the way, such as the picture failing, the app still quits. You just don't get the animation.

## Features

| Feature | Description |
|---|---|
| **Paper plane** | Wide and tall windows fold into a plane. |
| **Paper crane** | Squarish windows fold into a crane that flaps its wings as it leaves. |
| **A new flight every time** | Each one takes a random path: left or right, up or down. |
| **Matching paper** | The back of the paper is your window's average color, so dark apps fold into dark paper. |
| **"Save changes?" pop-ups** | If an app asks something first, the window comes straight back so you can answer. If your answer lets it quit, it still folds. |
| **Full-screen apps** | They fold over your desktop once macOS has slid back to it. |
| **Stays on top** | Keep working or swipe to another Space while it's flying. Clicks go straight through it. |
| **Reduce Motion** | If it's turned on in System Settings, windows fade out instead of folding. |
| **Off switch** | Untick **Fold windows on ⌘Q** in the menu to pause it. |

---

## FAQ

**Will I lose unsaved work?**
Origami never force quits anything. It sends apps a normal quit request, so they can still ask you to save.

**Why didn't my window fold?**
Check the menu bar icon first: it tells you if a permission is missing. Otherwise, only ⌘Q and **Quit** in the Dock fold windows. Quitting from the menu bar doesn't, and neither does an app with no window open on the current Space. Finder is always left alone.

**I turned on the permissions and it still doesn't work.**
Quit Origami and open it again. macOS only applies them when the app starts.

---

## Building from source

You need Xcode 16 or later.

```bash
git clone https://github.com/samzeh/origami.git
cd origami
./Scripts/make-app.sh release
open "Origami.app"
```

Without a code signing certificate, macOS treats every build as a new app, so the permissions stop working after you rebuild. Clear the old ones, then turn both on again:

```bash
tccutil reset Accessibility com.samzehuang.Origami
tccutil reset ScreenCapture com.samzehuang.Origami
```

If you have a certificate, the build script uses it automatically.

### What's where

| Folder | What's in it |
|---|---|
| `Sources/Origami` | The menu bar app. |
| `Sources/OrigamiKit` | Everything else: catching ⌘Q, taking the picture, the folding and the flying. |
| `Sources/origami-capture` | A command-line tool for trying things out without quitting an app. |
| `Tests` | The tests. |

Run the tests:

```bash
swift test
```

Watch the frontmost window fold without quitting it, after a 3 second countdown:

```bash
swift run origami-capture --fold
```

This tool also saves its picture of the window to a `captures` folder, and your terminal needs Screen Recording permission to run it.

The folds are drawn with Metal. The crease patterns and timing were designed in Figma, and the flight paths are worked out in code.

---

## Credits

The idea was inspired by [pranaviram](https://x.com/pranavibuilds) and their [Origami Motion plugin for Figma](https://x.com/pranavibuilds/status/2131394043024212273), which was also used to design the folds.

## License

[MIT](LICENSE)
