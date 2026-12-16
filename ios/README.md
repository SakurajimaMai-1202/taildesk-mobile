# TailDesk iOS

English · [繁體中文](README.zh-TW.md)

The iOS layer of `taildesk-mobile`: an app written with UIKit (connect page, session page, settings), with the Rust core (`crates/tr-ffi`) linked in through the C interface
`include/taildesk_ffi.h`.

**Status: built and started on a cloud simulator, and also connected from the simulator to a real TailRemote v2.1.0 host in Direct mode, with touch and keyboard input verified on the host (on the same cloud Mac; details under "What was checked and what was not" in the top-level README); it has not been signed and has not been run on a physical device.**
On a GitHub Actions macOS machine (`.github/workflows/ci.yml`, 2026-12-16, two runs, for commits `e113796` and `d4666a9`, Xcode 16.4, XcodeGen 2.49.0):
`project.yml` generates a project, the 27 tests of `TailDeskTests` passed, `tr-ffi` built a static library for `aarch64-apple-ios-sim`,
`TailDesk` built and linked for the simulator (`CODE_SIGNING_ALLOWED=NO`), and the app started on an iPhone simulator with its process still alive after 15 seconds.
It has not been built for the device target (`aarch64-apple-ios`). Against the real host (commit `53f491a`), a UI test injected a one-finger drag, a tap, a two-finger tap, a long-press drag, a two-finger pan, the Esc key and keyboard text, and each arrived on the host; no finger has touched the screen, and reconnecting after a real network interruption has not been tested.
The dark interface, key row, settings and demo mode added after those two runs were built in the run for commit `0ca23d8`: the 33 tests of `TailDeskTests` passed, and the app opened each of the eight screens once using the demo arguments with the process still alive each time; the screenshots are in `docs/showcase/raw/ios-*.png`. The eight screens were captured again with the English interface at commit `97fff0b`.

## Contents

| Path | Contents |
|---|---|
| `project.yml` | The XcodeGen project description (the Xcode project file is not kept in version control) |
| `TailDesk/AppDelegate.swift` | App entry point and SceneDelegate |
| `TailDesk/MainViewController.swift` | The main screen, two pages that fade into each other: the connect page (Host address, Token, Connect, Settings, Demo mode) and the session page (top bar, remote screen, special-key row, text row) |
| `TailDesk/Theme.swift` | Colors, corner radii, font sizes, animation durations, and the shared buttons and input fields |
| `TailDesk/KeyRowView.swift` | The special-key row (Esc, Tab, modifier keys, arrow keys, F1 to F12) |
| `TailDesk/SettingsViewController.swift`, `TailDesk/AppSettings.swift` | The settings page and the values it stores in `UserDefaults` (key names start with `taildesk.`; no secrets are stored) |
| `TailDesk/DemoMode.swift` | Demo mode: it does not use the network, the picture is a test pattern drawn by the app itself, and the top bar always shows "Demo mode". Launch argument `-demo <connect\|error\|connecting\|reconnecting\|unstable\|session\|keys\|settings>` |
| `TailDesk/PerfProbe.swift` | For measurement: when launched with `-demo`, it writes the time from launch to the first screen to `perf-probe.txt` in Documents; with `-perfProbe 1` it additionally runs about 4 seconds of animation and records the interval of every frame |
| `TailDesk/SessionController.swift` | Manages one session from start to finish; all `tr_session_*` calls are in this file's `NativeSession` |
| `TailDesk/SessionDecisions.swift` | The "what happened, what to do next" decisions; does not depend on UIKit |
| `TailDesk/VideoDecoderPipeline.swift` | VideoToolbox decoding, drawn to `AVSampleBufferDisplayLayer` |
| `TailDesk/RemoteSessionView.swift` | The trackpad-style pointer and gestures, and the feedback layers for taps, drags and scrolling |
| `TailDesk/TailRemoteApiClient.swift` | HTTP signaling with the host |
| `TailDesk/TailscaleNetProbe.swift` | Finds this device's Tailscale address |
| `TailDesk/Info.plist`, `TailDesk/TailDesk-Bridging-Header.h` | App configuration; lets Swift see the C header |
| `TailDeskTests/SessionDecisionsTests.swift` | XCTest for `SessionDecisions.swift` |

## Building

You need a Mac with Xcode, Rust (including the iOS targets) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) installed.
The crypto library the core uses contains C and assembly (see "Crypto backend" in the root README), so the Xcode command-line tools are required;
on GitHub's macOS machines it builds with nothing installed besides Xcode, Rust and XcodeGen.

```bash
# 1. Build the Rust core's static library at the repo root
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
cargo build -p tr-ffi --release --target aarch64-apple-ios        # physical device
cargo build -p tr-ffi --release --target aarch64-apple-ios-sim    # simulator (Apple silicon Mac)

# 2. Generate the Xcode project
cd ios
xcodegen generate
open TailDesk.xcodeproj
```

In Xcode, choose your own signing team, replace `com.example.taildesk` with your own bundle identifier, and then build `TailDesk`.
These two are deliberately not written into `project.yml`.

The simulator has no hardware HEVC decoding and will use H.264; Serve mode needs this device itself to have a Tailscale address, which the simulator mostly does not.

### Link settings

`project.yml` links `target/<target>/release/libtr_ffi.a` by its full path. The same directory also holds `libtr_ffi.dylib`
(the crate produces both), and writing `-ltr_ffi` would pick the dylib first, so it is not written that way.

Besides the static library itself, `Security.framework`, `-lresolv` and `-liconv` are added. These three follow what the Rust standard library
commonly needs on Apple platforms. The simulator build linked successfully with this configuration; at that time `--print native-static-libs` printed
`-liconv -lSystem -lc -lm`, without `-lresolv`, so `-lresolv` may be unnecessary (leaving it in caused no error). The list for the device target has not been looked at; use this command to see it:

```bash
cargo rustc -p tr-ffi --release --target aarch64-apple-ios --crate-type staticlib -- --print native-static-libs
```

### Tests

```bash
xcodebuild test -project TailDesk.xcodeproj -scheme TailDeskTests \
  -destination 'platform=iOS Simulator,name=<simulator name>'
```

The test target compiles only `SessionDecisions.swift` and the tests themselves; it needs neither the app nor the Rust library. The earliest two runs ran the 27 tests that existed then; 6 were added later (modifier-key state, pointer speed), and all 33 passed in the run for commit `0ca23d8`.

## Usage

- **Serve mode**: enter the `https://…` URL the host shows; no token is needed. Tailscale on this device must be connected first.
- **Direct mode**: enter `http://IP address:port`, then the token the host shows. Enter an IP address, not a domain name (for the reason, see below).

Once connected: moving one finger moves the pointer, a tap is the left button, holding for about 0.4 seconds and then moving is a drag, a two-finger tap is the right button, and moving two fingers scrolls.
Tapping "Send" on the input row at the bottom types the text on the host; when the input row is empty, "Send" is Enter.
When the host is Windows there is one more button, Ctrl+Alt+Del.

## Chosen defaults

| Item | Value | Notes |
|---|---|---|
| Minimum system version | iOS 15.0 | Uses the async API of `URLSession` and `keyboardLayoutGuide` |
| Swift language mode | 5 | Strict concurrency checking is not turned on |
| App lifecycle | UIScene | The scene configuration is given in code; `Info.plist` only declares that multiple windows are not supported |
| Picture request | 60 fps, at most 25 Mbps, no audio | Width and height are the screen's physical pixels, with the long side as the width |
| Codec | HEVC if both the host and the device support it, otherwise H.264 | The level is the lowest one that fits the requested picture, at most 5.1; it is derived from the picture size, not a decoding capability that was queried |
| HEVC cannot be decoded | DELETE the session and offer again with H.264, done once per connection | Later reconnects also use H.264 |
| Decoding fails before there is any picture | Request a keyframe and try again; stop after 3 times in a row | 3 is a value this project picked |
| Waiting for the first picture | 20 seconds | A value this project picked. The core does not report packets that could not be sent, so there has to be a deadline |
| Frames queued for decoding | At most 30; beyond that, drop up to the next keyframe | A value this project picked |
| The first connection fails | No automatic retry; the reason is shown directly | |
| Disconnected after a picture has been seen | Reconnect automatically; the interval and the time to give up are decided by the core's `tr_reconnect_delay_ms` | Each time is a new prepare and offer; the old session is DELETEd and the old handle is destroyed |
| 401 | Stop and go back to entering the token | A wrong token is not retried |
| 403, 409, 429, other 4xx | Stop and show the reason | |
| 404 | Read status again and try once more; stop if it is still 404 | |
| Token | Kept in memory only | Not stored in the Keychain; it has to be entered again every time the app is opened |
| Cookie | Kept only in this connection's `URLSession` (ephemeral) | |

## App Transport Security and the local network permission

Direct mode sends requests to `http://address:port` (no TLS), which iOS blocks by default. `Info.plist` turns on only
`NSAllowsLocalNetworking`; it does not use `NSAllowsArbitraryLoads` and lists no exception domains:

- According to Apple's documentation, this key lets through IP addresses, host names without a domain, and `.local` names.
  **This has not been verified on a device**, in particular whether Tailscale's 100.x addresses are included.
- `http://` URLs with a full domain name are still blocked. ATS exception domains have to be written one by one in `Info.plist`, and everyone's
  tailnet name is different, so they cannot be listed in advance; the only way to let them through would be to turn ATS off entirely, so that was not done.
- Serve mode is HTTPS and needs no exception.

`NSLocalNetworkUsageDescription` is filled in: when Direct mode connects to a host on the same local network, iOS asks the user whether to allow it.
If the user declines, HTTP requests fail; the UDP flow that carries the video, however, reports no error even though nothing can be sent, so the screen shows "The host didn't answer in time".
Traffic that goes through Tailscale does not need this permission. Bonjour is not used, so there is no `NSBonjourServices`.

## Known unconfirmed points

- Which iOS version `AVSampleBufferDisplayLayer.isReadyForDisplay` and `kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder`
  each became available in was written from memory (17.4 and 17.0); both are wrapped in `#available`.
- After the app goes to the background iOS suspends it and the connection drops; on returning to the foreground it comes back by reconnecting. Keeping the connection alive in the background is not implemented.
- A two-finger tap sends the right click when the fingers lift without having moved; once two fingers move it is a scroll and no click is sent (changed in commit `2af682b`; before that, touching down with two fingers sent the right click at once).
- Only the cursor shapes `text` (drawn as a vertical line) and `none` (faded) are handled; all others are drawn as an arrow.
- No physical keyboard, clipboard, audio or switching between multiple displays. The only modifier keys are Ctrl, Alt, Shift and Meta on the on-screen key row (tap to hold; released after the next key or text is sent).
