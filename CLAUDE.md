# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Keydeck is a native macOS menu bar app: one **main** Mac's mouse and keyboard control paired **receiver** Macs on the same network. Fixed constraints: no accounts or cloud, no third-party dependencies, macOS 14+, Apple silicon only.

## Commands

```sh
./build.sh                         # release build, signed: build/Keydeck.app and build/Keydeck.zip
./build.sh dmg                     # build, then package build/Keydeck-<version>.dmg for a GitHub release
./build.sh deploy [mac.local ...]  # build, then install and open here and on other Macs over SSH
./build.sh clean

cd Core && swift test                                                         # all unit tests
cd Core && swift test --filter PairingTests                                   # one suite
cd Core && swift test --filter SwitchboardTests/crossingHandsOverAndComesBack  # one test

# End-to-end rehearsal: one main and two receivers as separate processes on this machine
xcodebuild -project Keydeck.xcodeproj -scheme Keydeck -configuration Debug -derivedDataPath build/debug CODE_SIGNING_ALLOWED=NO build
scripts/rehearse.sh [screenshot-folder]    # SUFFIX=1 lets several run at once, APPEARANCE=light for light screenshots
```

- `Keydeck.xcodeproj` is generated from `project.yml`. Edit the latter, and run `xcodegen generate` after adding or removing files in `App/` (`build.sh` does this, plain `xcodebuild` does not).
- Release builds must be signed with the "Keydeck Local Signing" certificate. macOS ties the Accessibility permission to it, so another signature makes users grant it again.
- `build.sh deploy` installs and launches the real app, which captures input once it has permission. Set `INSTALL_DIR` to try it elsewhere.

## Architecture

`Core/` (package `KeydeckCore`) holds everything that can be tested without permissions. `App/` holds system access, the two controllers and the SwiftUI views. Put new logic in Core where possible.

**Input path on the main Mac:** `EventTap` (its own thread) → `InputEngine` (one lock) → `Switchboard` (pure state machine) → a `Decision`: whether to hide the event from this Mac, plus `Effect`s that the engine carries out in order, such as sending a message or parking the pointer. All rules about who gets an event belong in `Switchboard`. The tap sits in front of all of the Mac's input, so nothing on this path may block; the interface is told through `onNotice` and `onMain`.

**Input path on a receiver:** `Peer` (channel queue) → `Injector` → `CGEvent.post`, bypassing the main thread. `Injector` tracks held keys and buttons and releases them when control leaves or the connection drops. Injected events carry `EventFactory.marker`, so a main Mac never captures them again.

**Controllers:** `AppModel` owns settings, pairings and a 0.5 s tick, and creates either `MainController` or `ReceiverController` depending on the role. The main Mac connects to receivers, never the reverse. A receiver has exactly one main Mac; changing role wipes pairings.

**Coordinates:** each Mac uses its own global points. `Arrangement` places all Macs in one layout in millimetres, with a Mac's origin at the top left of its primary display, and finds crossings by looking straight across from the exit point. Offline Macs are skipped, and a Mac's own displays block the way. Layouts are saved per arrangement of the main Mac's displays.

**Pairing and transport:** two Bonjour services. `_keydeck-pair._tcp` is plain TCP, advertised only while a receiver accepts pairing; `PairingHandshake` commits to a key before the other side's is seen, then people compare a six-digit code. `_keydeck._tcp` is TLS with the resulting pre-shared key, using the main Mac's device ID as the key identity. The cipher suite is set by raw value because Network.framework rejects external pre-shared keys with TLS 1.3.

**Wire format:** an unknown `Message` closes the connection, so bump `Hello.currentVersion` when messages change incompatibly. All Macs must then be updated together.

**Clipboard:** sent when the pointer crosses, in chunks so that input is never held up, and tracked by pasteboard change count. Apps clear the pasteboard and fill it a moment later, so an empty one may just not be ready. Reading can block on a macOS permission prompt: go through `SystemClipboard`, never read on the main or input thread.

## Testing limits

- `Rehearsal` (debug builds only) is active when `KEYDECK_PROFILE` is set, as `rehearse.sh` does. A debug build started without it acts on the real system.
- In a rehearsal, every function that captures or posts input, locks, wakes or uses the clipboard must check `Rehearsal.isActive` itself. Never count on a missing permission: copies started from a terminal inherit its Accessibility permission and would take over the real mouse and keyboard. `rehearse.sh` stops if a copy owns an event tap.
- Neither the unit tests nor the rehearsal cover `EventTap`, `ParkedPointer`, real event injection, typing at the lock screen, `Session.lockScreen` or waking a sleeping Mac. Those need two Macs.
- Swift Testing macros cannot call mutating methods, so tests wrap structs like `Switchboard` in a small class.
- Locking the screen and hiding the pointer in the background use private functions looked up with `dlsym`. Keep their fallbacks.
