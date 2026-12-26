<div align="center">

<img src="docs/icon.png" width="128" alt="Keydeck icon">

# Keydeck

**One mouse and keyboard for all your Macs.**

Push the pointer past the edge of your screen and carry on working on the next Mac.<br>
No account. No cloud. Just your own network.

![macOS 14 or later](https://img.shields.io/badge/macOS-14%2B-1f6feb?style=flat-square&logo=apple&logoColor=white)
![Apple silicon](https://img.shields.io/badge/Apple-silicon-444?style=flat-square)
![Swift 6](https://img.shields.io/badge/Swift-6-f05138?style=flat-square&logo=swift&logoColor=white)
![No dependencies](https://img.shields.io/badge/dependencies-none-2da44e?style=flat-square)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screens-dark.png">
  <img src="docs/screens-light.png" width="720" alt="Keydeck's Screens page: three Macs side by side, drawn to scale">
</picture>

</div>

## Why Keydeck

Apple's Universal Control is excellent, as long as every Mac is signed in to the same Apple Account. Keydeck is for the
other desks: a work Mac next to a personal one, a shared studio machine, or anywhere you'd rather not sign in at all.

## Features

- **Follows your real desk.** Arrange your screens the way they physically stand. They are drawn to scale, so the pointer
  crosses at the same height even between very different displays.
- **Pairs in seconds.** Compare a six-digit code on both screens, once. Every connection after that is encrypted.
- **Shares the clipboard.** Copy text or an image on one Mac and paste it on the next.
- **Switches from the keyboard.** Jump straight to any Mac, or lock the pointer to one screen for games and full-screen apps.
- **Locks and wakes together.** Lock your main Mac and the others lock too.
- **Always lets you back.** If another Mac stops answering, control returns to yours within seconds.
- **Stays out of the way.** A small native menu bar app, written in Swift with no third-party code.

<div align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pairing-dark.png">
  <img src="docs/pairing-light.png" width="49%" alt="Pairing two Macs by comparing a six-digit code">
</picture>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/shortcuts-dark.png">
  <img src="docs/shortcuts-light.png" width="49%" alt="The Shortcuts page, where every shortcut can be changed">
</picture>
</div>

> [!NOTE]
> **Keydeck is at an early stage.** Pairing, switching, the clipboard and recovery are covered by automated tests that run
> several copies on one Mac. Control between separate physical Macs, including typing at the lock screen, still needs
> real-world testing.

## Get started

### 1. Install it

Download the DMG from the [latest release](https://github.com/rea-and/keydeck/releases/latest), open it and drag Keydeck to
Applications on every Mac. It is not notarized by Apple, so macOS blocks it the first time: go to
**System Settings > Privacy & Security** and click **Open Anyway**.

Choose **Main Mac** on the Mac with the mouse and keyboard, and **Receiver** on the others. Then go to [Pair](#2-pair).

<details>
<summary><b>Or build it yourself</b></summary>

<br>

You need Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) and a free, self-made signing
certificate, which lets macOS remember Keydeck's permissions between updates. To create it, open **Keychain Access** and choose
**Certificate Assistant > Create a Certificate…**, with:

| Field | Value |
| --- | --- |
| Name | `Keydeck Local Signing` |
| Identity Type | Self-Signed Root |
| Certificate Type | Code Signing |

Then:

```sh
git clone https://github.com/rea-and/keydeck.git
cd keydeck
./build.sh deploy
```

This builds Keydeck, installs it in Applications and opens it.

To install it on your other Macs over SSH, turn on Remote Login there (**System Settings > General > Sharing**), then run:

```sh
./build.sh deploy macbook.local mini.local
```

If you replace the downloaded app with your own build, or the other way round, macOS asks for its permissions again.

</details>

### 2. Pair

Allow Accessibility on every Mac, and local network access if asked. On the main Mac, click **Pair** next to the other Mac,
check that the codes match, and drag the screens into place.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>Esc</kbd> | Return to the main Mac |
| <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>L</kbd> | Lock the pointer to the current screen |
| <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>1</kbd>, <kbd>2</kbd>, … | Switch to a paired Mac |

You can change all of them in the app.

## How it works

```mermaid
flowchart LR
    subgraph main ["Main Mac"]
        A["Mouse and keyboard"] --> B{"Which Mac is<br>the pointer on?"}
        B -->|this one| C["Your apps"]
    end
    subgraph receiver ["Receiver"]
        D["Replay input"] --> E["Its apps"]
    end
    B -->|another one, encrypted| D
```

The main Mac decides where each event belongs before any app sees it. Events for another Mac are hidden from your own and sent
straight across. Nothing passes through a server.

## Privacy and security

- **Pairing** uses a Curve25519 key exchange, confirmed by comparing the six-digit code on both screens.
- **Connections** use TLS 1.2 with ECDHE-PSK and ChaCha20-Poly1305, so recorded traffic stays unreadable even if a key leaks later.
- **Keys** are stored in the macOS keychain.
- **What you type** is never logged.
- **The clipboard** leaves out files, and anything password managers mark as private.

## Good to know

- Each Mac uses its own keyboard layout, so choose the same one everywhere.
- Trackpad pinches and multi-finger swipes stay on the main Mac, because macOS has no public way to replay them.
- Keydeck starts after you log in, so it can't type at the login window after a restart.
- macOS may ask before Keydeck reads the clipboard. To allow it for good, go to **Privacy & Security > Paste from Other Apps**.
- To wake a Mac that is fully asleep, turn on **Wake for network access** on it. Ethernet is more dependable than Wi-Fi.
- If the pointer is invisible on a Mac without its own mouse, turn on **Mouse Keys** there, under **Accessibility > Pointer Control**.
- Keep every Mac on the same version of Keydeck.
- Locking the screen and hiding the pointer rely on private macOS functions, which an update could change.

## Development

```sh
./build.sh                  # build and sign build/Keydeck.app
./build.sh dmg              # build and package build/Keydeck-<version>.dmg
./build.sh clean            # delete everything that was built
cd Core && swift test       # run the unit tests
```

`Core` holds the logic and its tests, `App` the system access and interface. [CLAUDE.md](CLAUDE.md) describes the architecture
and the multi-Mac rehearsal in detail.

## License

[MIT](LICENSE)
