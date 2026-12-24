# Keydeck

Use one Mac's mouse and keyboard on your other Macs. Push the pointer past the edge of a screen and it
continues on the next Mac. No accounts and no cloud: the Macs talk directly over your own network, encrypted.

## Set up

1. Run `./build.sh deploy` to build Keydeck, install it in Applications and open it. Choose **Main Mac**.
2. Install it on each other Mac and choose **Receiver**. Either:
   - turn on Remote Login there (System Settings > General > Sharing) and run `./build.sh deploy name.local`, or
   - copy `build/Keydeck.zip` over, unzip it, move it to Applications and open it. If macOS refuses, use
     System Settings > Privacy & Security > **Open Anyway**.
3. Allow Accessibility on every Mac, and local network access if asked.
4. On the main Mac, click **Pair** next to the other Mac, and confirm on both that the codes match.
5. Drag the screens to match your desk.

## Shortcuts

All can be changed on the Shortcuts page.

| Shortcut | Does |
| --- | --- |
| Control-Option-Command-Escape | Returns to the main Mac and unlocks the pointer. Works even if the other Mac hangs. |
| Control-Option-Command-L | Locks the pointer to the current screen |
| Control-Option-Command-1, 2, … | Switches to a paired Mac |

Control also returns by itself when a receiver stops answering for about 2 seconds.

## Good to know

- Requires macOS 14 or later on Apple silicon.
- The clipboard (text and images, up to 64 MB) follows the pointer. Files and items marked private by
  password managers are never sent. Recent macOS versions ask before an app reads the clipboard: allow
  Keydeck under Privacy & Security > Paste from Other Apps.
- Trackpad pinches and multi-finger swipes stay on the main Mac, because macOS has no public way to replay them.
- Keydeck runs after you log in, so it cannot type at the login window after a restart.
- Waking a Mac that is fully asleep needs "Wake for network access" on that Mac. Ethernet is more dependable than Wi-Fi.
- If the pointer is invisible on a receiver that has no mouse of its own, turn on Mouse Keys there
  (System Settings > Accessibility > Pointer Control).
- Locking the screen and hiding the pointer use private macOS functions, which an update could change.

## Security

Pairing uses a Curve25519 key exchange confirmed by a six-digit code on both screens. After that, each connection
requires the shared secret (TLS 1.2, ECDHE-PSK with ChaCha20-Poly1305), which is kept in the keychain. What you type is
never logged; a receiver only counts key presses while its screen is locked.

## Build and update

    ./build.sh                          # build and sign build/Keydeck.app and build/Keydeck.zip
    ./build.sh deploy                   # build, then install and open it on this Mac
    ./build.sh deploy mini.local ...    # the same, and on other Macs over SSH
    ./build.sh clean                    # delete everything that was built

Keep all Macs on the same version. Settings, pairings and permissions survive an update.

## Develop

Needs Xcode, xcodegen and a code signing certificate named "Keydeck Local Signing" in the login keychain.

- `Core/`: layout, switching logic, pairing, encrypted connections, clipboard. Test with `cd Core && swift test`.
- `App/`: input capture and replay, the main and receiver controllers, and the interface.
- `project.yml`: the source of `Keydeck.xcodeproj`. Edit this, not the project.
- `scripts/rehearse.sh`: runs a main Mac and two receivers on one machine, using the debug build in `build/debug`:
  `xcodebuild -project Keydeck.xcodeproj -scheme Keydeck -configuration Debug -derivedDataPath build/debug CODE_SIGNING_ALLOWED=NO build`
