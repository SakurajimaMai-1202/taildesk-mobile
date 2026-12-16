# taildesk-mobile

English · [繁體中文](README.zh-TW.md) · [简体中文](README.zh-CN.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Deutsch](README.de.md) · [Español](README.es.md) · [Français](README.fr.md)

A mobile client for TailRemote v2.1.0 hosts. The core is written in Rust; Android (Kotlin) and iOS (Swift) each have a thin shell on top of it.
The license is AGPL-3.0 (version 3 only, `AGPL-3.0-only`); the full text is in [LICENSE](LICENSE). For where the protocol comes from and other notes, see [NOTICE.md](NOTICE.md).

## Showcase

![TailDesk: the remote Mac desktop as seen in the iPhone simulator in landscape and in portrait, next to the host's own screen](docs/showcase/hero.png)

**Every phone screen below is a real screenshot from an emulator or simulator**, saved on a GitHub Actions machine by the emulator's or simulator's own screenshot command, with its content not retouched
(the landscape one was saved in portrait orientation and has been rotated upright); the frames, background and captions in the pictures were laid out with `tools/showcase/make_gallery.py`.

### Connected to a real host

![TailDesk in the iOS simulator connected to TailRemote v2.1.0: the remote desktop, text typed from the phone, the special-key row, and on the right the host's own screen](docs/showcase/real-session.png)

TailDesk in the iOS simulator connected to a TailRemote v2.1.0 host in Direct mode, with both running on the same GitHub Actions cloud Mac (commit `4298e48`, `.github/workflows/real-host.yml`).
What the phone shows is that Mac's desktop; a line of text sent from the phone appears in the document open on the host, and the picture on the right was taken on the host at the same time.
The document window and the wallpaper on the desktop were opened and set by the test script. This only verified Direct mode on a single machine:
**Android has not connected to a real host yet** (the Android emulator could not boot on the cloud Windows machine; see "What was checked and what was not" below),
and Tailscale Serve mode, a real network between two machines, and a physical phone have not been tried yet.

### Android

![Eight Android screens: the connect page, a connection-failure message, Connecting, Reconnecting, Unstable, the remote screen, the special-key row, Settings](docs/showcase/android-screens.png)

Android 14 (API 34, x86_64) emulator, the debug APK of commit `4298e48`.
The ones marked "Demo screen" in the corner are the app's built-in demo mode: the test pattern is drawn locally by the app itself, nothing goes over the network, and no input is sent.
The Connecting, Reconnecting and Unstable states are also switched on directly by demo mode to show the layout; they are not a real connection in progress.

### iOS

![Eight iOS screens: the connect page, a connection-failure message, Connecting, Reconnecting, Unstable, the remote screen, the special-key row, Settings](docs/showcase/ios-screens.png)

iPhone simulator (Xcode 16.4), an unsigned build of commit `4298e48`. This set is demo mode as well; the screens from the connection to a real host are in the section above.

### Landscape

![The remote Mac desktop with the iPhone in landscape (captured while connected to a real host)](docs/showcase/landscape.png)

The same connection as above; the phone was turned to landscape after connecting. For Android landscape, the emulator did not rotate in this round, so no picture is included.

### Slideshow

![A slideshow of the same set of screenshots](docs/showcase/tour.gif)

This is a slideshow made by joining the demo-mode **still screenshots** one after another. It is **not a screen recording**; transition and gesture animations cannot be seen here.

### Smoothness (rough measurements on the emulator and the simulator)

| Item | Android emulator | iOS simulator |
|---|---|---|
| Cold start to the first screen, three runs | 4014, 2828, 2358 ms (TotalTime from `am start -W`) | 300, 341, 301 ms (process start to first frame) |
| Frame time in demo mode | 91 frames, median 109 ms, 90th percentile 150 ms (`dumpsys gfxinfo`, with the screen swiped by commands in between) | 250 frames each time, average 16.67 ms, 0 frames over 25 ms (interval between display-refresh callbacks) |

These numbers are **only a rough guide**: the Android emulator had no GPU and rendered in software, so the slowness measured cannot be attributed to either the app or the emulator; the iOS simulator ran on a cloud Mac and does not represent a phone.
What was measured is demo mode (a locally drawn pattern), **not the real video decoding path**. Latency and dropped frames on a physical phone and with a real host have not been measured.
The numbers come from the GitHub Actions run for commit `0ca23d8`.

### Test output

The verbatim output of `cargo test --workspace` on Linux x86_64 is in [docs/showcase/terminal-tests.txt](docs/showcase/terminal-tests.txt) (91 tests passed; saved before the interface redesign, and the Rust part has not changed since).

## Contents

| Path | Contents |
|---|---|
| `crates/tr-proto` | Types for HTTP signaling, the input packet format, H.264/HEVC access-unit and SPS parsing, screen coordinate conversion, reconnect intervals |
| `crates/tr-input` | State machines for pointer, scroll wheel, keyboard and text input |
| `crates/tr-rtc` | The WebRTC session, written with `str0m` 0.26.0, on one IO thread |
| `crates/tr-ffi` | The C API for iOS (`include/taildesk_ffi.h`), and the JNI entry points and MediaCodec decoding for Android |
| `tools/desktop-smoke` | A command-line tool that runs one connection against a host from the desktop |
| `android/` | Source of the Android app and its Gradle configuration files (`*.gradle.kts`; there is no Gradle wrapper). See [android/README.md](android/README.md) |
| `ios/` | Source of the iOS app and the XcodeGen project description `project.yml` (there is no `.xcodeproj`; generate it with XcodeGen). See [ios/README.md](ios/README.md) |

The apps for both platforms have been built on GitHub Actions (see "Cloud builds" below) and have not been run on a physical device. Only the iOS simulator and `desktop-smoke` have connected to a real host (see "What was checked and what was not" below).

`tr-ffi` produces both a dynamic library and a static library (`crate-type = ["cdylib", "staticlib"]`): Android uses `libtr_ffi.so`;
in the iOS output directory `libtr_ffi.dylib` and `libtr_ffi.a` sit side by side, so `ios/project.yml` links the `.a` by its full path instead of using `-ltr_ffi`.

## Building and testing on the desktop

Requires Rust 1.89 or later and a C compiler (for the reason, see "Crypto backend" below).

```bash
cargo build --workspace --all-targets
cargo test --workspace
cargo clippy --workspace --all-targets
cargo check -p tr-ffi --features host-typecheck   # type-check the Android JNI and decoding code on the desktop
cargo build -p desktop-smoke --release
```

Exit codes of `desktop-smoke <URL> [normal|hold-video-ready|two-moves|kill-held-input]`:
0 at least one keyframe was received; 1 a step before connecting failed; 2 engine error; 3 no keyframe; 4 the connection dropped.
`kill-held-input` deliberately ends abruptly and always returns 0. Exit code 0 does not mean that the behavior each mode is meant to exercise is correct; that has to be checked on the host side.

## Crypto backend

The workspace uses `str0m`'s `rust-crypto` feature. This configuration still compiles C and assembly:

```
tr-ffi → tr-rtc → str0m 0.26.0 → str0m-rust-crypto 0.7.0 → dimpl 0.9.0 (feature rcgen) → aws-lc-rs → aws-lc-sys
```

`str0m-rust-crypto` enables `dimpl`'s `rcgen` feature, and `dimpl`'s `rcgen` feature pulls in its `aws-lc-rs` feature.
So building for Android needs the NDK toolchain (`aarch64-linux-android-clang`); without it the build stops at the `aws-lc-sys` build script.

`cargo tree` shows that with `str0m`'s `apple-crypto` feature instead, `aws-lc-sys` is not in the dependency graph.
Only the dependency graph was looked at; nothing was compiled. The build script of `str0m-apple-crypto` uses the Swift toolchain. The workspace has not switched to it so far.

## Cloud builds

`.github/workflows/ci.yml` builds on GitHub Actions, so you do not need your own Mac or Android SDK:

| Job | Machine | What it does | When it runs |
|---|---|---|---|
| Rust core | Linux | Build, test, `host-typecheck`, and a check with the minimum version declared in `rust-version` | Every push |
| Android | Linux | Builds `libtr_ffi.so` with the NDK (arm64-v8a, x86_64); Gradle runs the unit tests and assembles the debug APK | Every push |
| Android emulator screenshots | Linux | Installs the APK in the emulator, captures each screen using the demo arguments, and roughly measures start-up time and frame time | Triggered manually, or when the commit message contains `[ci shot]` |
| iOS | macOS | XcodeGen generates the project, runs the unit tests, builds the Rust static library, builds the app for the simulator (unsigned), captures each screen using the demo arguments, and roughly measures start-up time and frame time | Triggered manually, or when the commit message contains `[ci ios]` |
| Connect to a real host (`real-host.yml`) | Windows, macOS | Downloads the TailRemote v2.1.0 host and runs it on the same machine, connects to it in Direct mode with `desktop-smoke` or the app in an emulator or simulator, and takes screenshots | Pushes on non-main branches that touch this workflow, `tools/realhost/` or `tools/desktop-smoke/`, and then depending on `[ci host]`, `[ci host-ios]`, `[ci host-android]` in the commit message; it can also be run manually |

Pushes that change only documentation (`*.md`, `docs/`, `tools/showcase/`, `LICENSE`) do not trigger it; neither does a commit message containing `[skip ci]`.
macOS machines are billed at a higher multiplier than Linux, so the iOS job does not run every time.
The Android job does not put a Gradle wrapper in the repository: it uses the machine's Gradle to generate an 8.9 wrapper in an empty directory and then uses that.

## What was checked and what was not

Checked (Linux x86_64 desktop):

- The `cargo` commands in "Building and testing on the desktop" above.
- `include/taildesk_ffi.h` was syntax-checked with a C11 compiler.
- The packet format, the input state machines, SPS parsing, coordinate conversion, reconnect intervals, the decoder's decision logic and the thread safety of the C API each have unit tests.

The commit history was rewritten once before the repository was made public: only the email address on the first commit was replaced, and file contents did not change. The commit IDs in this document are the ones after the rewrite; the records of the GitHub Actions runs from that time have been deleted and cannot be found on the web.

Checked (GitHub Actions, 2026-12-16, two runs, for commits `e113796` and `d4666a9`):

- Android: `cargo ndk` built `libtr_ffi.so` for arm64-v8a and x86_64 with the NDK; 20 JNI symbols are exported, the same number as the `external fun` declarations in `NativeBridge.kt`;
  the 68 tests of `testDebugUnitTest` passed; `assembleDebug` produced a debug APK that contains `libtr_ffi.so` for both ABIs.
- iOS: XcodeGen 2.49.0 can read `project.yml`; the 27 tests of `TailDeskTests` passed on Xcode 16.4;
  `tr-ffi` built a static library for `aarch64-apple-ios-sim`; `TailDesk` built and linked for the simulator (unsigned);
  the app started on an iPhone simulator and its process was still alive after 15 seconds.
- Android emulator (Android 14, API 34, x86_64): the debug APK installed, `MainActivity` cold-started successfully and stayed in the foreground, the process was still alive after 12 seconds, and there was no FATAL in logcat.

Checked again after the interface redesign (GitHub Actions, 2026-12-16, commit `0ca23d8`, all four jobs passed):

- Android: the 79 tests of `testDebugUnitTest` passed, and `assembleDebug` produced a debug APK.
- iOS: the 33 tests of `TailDeskTests` passed, and `TailDesk` built and linked for the simulator (unsigned).
- The emulator and the simulator: using the demo arguments, each of the eight screens (the connect page, a connection-failure message, Connecting, Reconnecting, Unstable, the remote screen, the special-key row, Settings) was opened once; the process was still alive every time, and there was no FATAL in Android's logcat.
  This only confirms that the screens appear; **nobody actually operated gestures or keys on the screen** (while measuring frame time on Android, a few swipes were made by command).

Connected to a real host (GitHub Actions, 2026-12-16, `.github/workflows/real-host.yml`; the host is the TailRemote v2.1.0 executable from the upstream release page, checked after download against the officially published SHA-256):

- `desktop-smoke` against the host on a Windows machine (commit `c41fe0f`): it connected in Direct mode and received the first H.264 keyframe (180145 bytes, as read from the log).
- The iOS simulator against the host on the same macOS machine (two runs, commits `00b1b8a` and `4298e48`): `GET /api/status` without a token returned 401; the app went from "Connecting" to "Connected" in about half a second;
  the host's desktop is visible in the screenshot; the 26 characters sent by the app appeared in the host's document (visible in the host's own screenshot); the host's status showed one direct session, 1024x768, 16 fps (second run).
  So that the host could capture the screen and send input on a machine with nobody at it, the script edited that disposable machine's privacy database directly (Screen Recording, Accessibility); on your own Mac, grant these by hand as TailRemote's instructions describe.

Not checked:

- **The Android app has not connected to a real host.** An attempt was made to run the host and the Android emulator together on a cloud Windows machine: that machine could not give the emulator hardware acceleration (WHPX could not create the virtual machine); after switching to software-only emulation the emulator's process started but did not last until the next step, restarting it made no difference, and it never once finished booting (five runs, the last one for commit `36d1345`). So on the Android side, decoding, touch and keyboard have not been tested against a real host.
- Against a real host, only Direct mode with the host and the client on the same machine has been verified. Tailscale Serve (https) mode, a real network between two machines, latency and dropped frames have not been tried.
- iOS against a real host: connecting, seeing the picture, sending a line of text, opening the special-key row and turning to landscape were triggered by the script through launch arguments; **nobody operated the screen with a finger**; whether moving the pointer by touch, taps, scrolling and special keys reach the host has not been verified.
- It has not been run on a physical device. On the emulator and the simulator it was only confirmed that the app starts and that each screen appears; nobody has actually used it to see whether transitions, gesture feedback and haptic feedback are smooth.
- iOS: it has not been built for the device target (`aarch64-apple-ios`) and has not been signed. `-lresolv` in the link settings may be unnecessary (see `ios/README.md`).
- Android: whether `libtr_ffi.so` meets the 16 KB page-size alignment requirement has not been checked; no release build or signing has been done.
- Detecting a dropped connection and reconnecting: only the pure functions that make the decision were tested; it was not tested against a real network interruption.
- Sending text as keystrokes when the host is Linux: the mapping table is a US keyboard layout written by this project itself and has not been verified against a host.

## Languages

The apps ship in English (default), Traditional Chinese, Simplified Chinese, Japanese, Korean, German, Spanish and French.
They follow the system language (on Android 13 and later the per-app language setting also works); there is no in-app language switch.
The translations of the apps and of these pages were machine-made and have not been reviewed by native speakers; corrections are welcome.
