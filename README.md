<img src="design/icon.png" width="96" alt="">

# Enma

A clipboard manager for the Mac that you use from the keyboard. Hold ⌥, tap V until you reach the copy you want, let go. It pastes.

I made it because I want to stay on the keyboard. Small things kept sending me to another app or to the mouse: changing the case of a word, sorting a few lines, reading what is inside a token, filling in a form field by field. Now each of them is one or two keys away from the paste.

It is a fast, ordinary clipboard manager first. The rest is there when you want it.

![A copied contact, taken apart into name, email, phone and address](design/screenshot.png)

[Website, with a demo you can try](https://enma.rajeshpandey.dev) · [Download](https://github.com/RajeshPandey057/enma/releases/latest/download/Enma.dmg) · free, macOS 14 or later, Apple silicon

## Some of what it does

Keep ⌥ down and press:

| Key | What happens |
|---|---|
| V | the next copy, and ⇧V for the one before |
| D | look inside: login tokens, Unix times, Base64, addresses, contacts, file paths |
| X | change it: case, sorting, sums, JSON, encoding, or paste it part by part. Pictures become WebP, videos a smaller MP4 or a GIF |
| R | paste several copies, or the items of a copied list, one per field |
| \| | run a shell command on it |
| F | search |
| N | add it to the scratchpad, a Markdown file |
| ? | every other key |

- Pastes fit the app they land in. Tab gives exactly what you copied.
- Passwords are kept, always hidden, and need Touch ID to be shown.
- API keys inside longer text are left out of a paste, unless you press U.
- WebP, video and GIF use `webp` and `ffmpeg` from Homebrew, which Settings can install. The original file is never changed.
- Settings are one text file, `~/.config/enma/config`. Any Ghostty theme works.

## Privacy

Your history stays on your Mac, encrypted, with the key in your Keychain. There is no account and no server of mine for it. Enma asks before it counts which features you use, and never counts what you copy. The code is in [Usage.swift](Sources/Enma/Usage.swift). A build you make yourself sends nothing.

Once a day it looks on GitHub for a new version. A download is used only when it carries the same developer signature as the copy you run. One switch turns this off.

## Install

[Download the disk image](https://github.com/RajeshPandey057/enma/releases/latest/download/Enma.dmg), or:

```
brew install rajeshpandey057/tap/enma
```

Coming from Maccy? Settings, history, has a button that brings over your copies and pins.

## Build it

You need macOS 14 or later, an Apple silicon Mac and Xcode.

```
swift test
./scripts/build.sh
open build/Enma.app
```

macOS asks for Accessibility access, because Enma listens for ⌥V and pastes for you.

## Bugs and ideas

Please open an issue, or write to hello@rajeshpandey.dev. Never paste a real password or key into one. For a security problem, please write instead of opening an issue.

I am not taking code from others yet. A paid iPhone app that shares `EnmaCore` is planned, and I need to own what goes into it.

## Licence

[GPL-3.0](LICENSE). The name Enma and the icon are not covered by it. Work by others is listed in [THIRD_PARTY.md](THIRD_PARTY.md).
