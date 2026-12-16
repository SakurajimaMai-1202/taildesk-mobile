# taildesk-mobile

TailRemote v2.1.0 主機的手機用戶端。核心用 Rust 寫，Android（Kotlin）和 iOS（Swift）各有一層薄殼。
授權是 AGPL-3.0（只有第 3 版，`AGPL-3.0-only`），全文在 [LICENSE](LICENSE)；協定來源和注意事項見 [NOTICE.md](NOTICE.md)。

## 展示

下面每一張圖都寫明它是什麼。**示意圖不是 App 的實際畫面；這個專案還沒有對真的主機連過線，所以沒有任何連線中的截圖或錄影。**

### 實際畫面（雲端模擬器上的真截圖）

| iOS | Android |
|---|---|
| <img src="docs/showcase/ios-first-screen.png" alt="iOS 模擬器上 App 的第一個畫面" width="300"> | <img src="docs/showcase/android-first-screen.png" alt="Android 模擬器上 App 的第一個畫面" width="300"> |

這兩張是**真的截圖**：App 在 GitHub Actions 的 iPhone 模擬器（Xcode 16.4）和 Android 14（API 34，x86_64）模擬器上啟動後的第一個畫面，
由模擬器自己的截圖指令存下來，沒有修過圖。**沒有連任何主機、沒有操作過畫面**，所以只看得到還沒連線的樣子；iOS 那張下半部的黑色區域是影像區，還沒有影像。
實際的版面以這兩張為準，下面的示意動畫只是在講流程。

### 介面流程（示意圖）

![介面流程的示意動畫，每一格上方都標著「示意圖，不是實際 App 畫面」](docs/showcase/ui-mockup.gif)

這是用 `tools/showcase/make_showcase.py` 畫出來的**示意動畫**，不是錄影，也不是截圖：手機外框、遠端桌面的內容、螢幕鍵盤都是畫的。
流程和文字照 App 的程式寫（輸入主機網址和 Token、連線、單指移動游標、鍵盤輸入、斷線後自動重連）。
動畫裡看得到 Ctrl+Alt+Del；實際的 App 只有主機是 Windows 時才顯示它。重連時畫面停住那一段是推測，沒有實測過。

### 測試輸出（真的指令輸出）

![cargo test --workspace 的輸出重播](docs/showcase/terminal-replay.gif)

![cargo test --workspace 的輸出摘要](docs/showcase/terminal-tests.png)

文字是 `cargo test --workspace` 在 Linux x86_64 上的真實輸出，原文在 [docs/showcase/terminal-tests.txt](docs/showcase/terminal-tests.txt)；
圖是把這些文字排成終端機的樣子，不是螢幕截圖。動畫的節奏是後製的。`$` 開頭的指令行和 `#` 開頭的那一行（91 個測試的加總）是另外加的，不是 cargo 印的。

![desktop-smoke 不帶參數時的輸出](docs/showcase/terminal-smoke-usage.png)

`desktop-smoke` 不帶參數時印出用法、結束碼 1。這只表示工具建得起來，**不是**對主機連線的結果。

## 內容

| 路徑 | 內容 |
|---|---|
| `crates/tr-proto` | HTTP 訊號的型別、輸入封包格式、H.264／HEVC 存取單元和 SPS 解析、畫面座標換算、重連間隔 |
| `crates/tr-input` | 指標、滾輪、鍵盤、文字輸入的狀態機 |
| `crates/tr-rtc` | 以 `str0m` 0.26.0 寫的 WebRTC 工作階段，一條 IO 執行緒 |
| `crates/tr-ffi` | 給 iOS 的 C API（`include/taildesk_ffi.h`）和給 Android 的 JNI 入口、MediaCodec 解碼 |
| `tools/desktop-smoke` | 在桌面上對一台主機跑一次連線的命令列工具 |
| `android/` | Android App 的原始碼和 Gradle 設定檔（`*.gradle.kts`；沒有 Gradle wrapper）。見 [android/README.md](android/README.md) |
| `ios/` | iOS App 的原始碼和 XcodeGen 的專案描述 `project.yml`（沒有 `.xcodeproj`，要用 XcodeGen 產生）。見 [ios/README.md](ios/README.md) |

兩個平台的 App 都在 GitHub Actions 上建置過（見下面「雲端建置」），沒有在實體裝置上跑過，也沒有對主機連過線。

`tr-ffi` 同時產生動態函式庫和靜態函式庫（`crate-type = ["cdylib", "staticlib"]`）：Android 用 `libtr_ffi.so`；
iOS 的輸出目錄裡 `libtr_ffi.dylib` 和 `libtr_ffi.a` 會並排，所以 `ios/project.yml` 用完整路徑連結 `.a`，不用 `-ltr_ffi`。

## 在桌面上建置和測試

需要 Rust 1.89 以上，以及一個 C 編譯器（原因見下面「加密後端」）。

```bash
cargo build --workspace --all-targets
cargo test --workspace
cargo clippy --workspace --all-targets
cargo check -p tr-ffi --features host-typecheck   # 在桌面上對 Android 的 JNI 和解碼程式做型別檢查
cargo build -p desktop-smoke --release
```

`desktop-smoke <網址> [normal|hold-video-ready|two-moves|kill-held-input]` 的結束碼：
0 至少收到一張關鍵幀；1 連線前的步驟失敗；2 引擎錯誤；3 沒有關鍵幀；4 連線中斷。
`kill-held-input` 會故意硬結束，固定回 0。結束碼 0 不代表各模式要觀察的行為正確，那要在主機那邊看。

## 加密後端

工作區用 `str0m` 的 `rust-crypto` 功能。這個設定仍然會編譯 C 和組合語言：

```
tr-ffi → tr-rtc → str0m 0.26.0 → str0m-rust-crypto 0.7.0 → dimpl 0.9.0（功能 rcgen）→ aws-lc-rs → aws-lc-sys
```

`str0m-rust-crypto` 開了 `dimpl` 的 `rcgen` 功能，而 `dimpl` 的 `rcgen` 功能會帶出它的 `aws-lc-rs` 功能。
所以替 Android 建置時需要 NDK 的工具鏈（`aarch64-linux-android-clang`）；沒有的話會停在 `aws-lc-sys` 的建置腳本。

`cargo tree` 顯示，改用 `str0m` 的 `apple-crypto` 功能時，相依圖裡沒有 `aws-lc-sys`。
這只看過相依圖，沒有編譯過；`str0m-apple-crypto` 的建置腳本會用到 Swift 工具鏈。工作區目前沒有改用它。

## 雲端建置

`.github/workflows/ci.yml` 在 GitHub Actions 上建置，不需要自己的 Mac 或 Android SDK：

| 工作 | 機器 | 做什麼 | 什麼時候跑 |
|---|---|---|---|
| Rust 核心 | Linux | 建置、測試、`host-typecheck`、用 `rust-version` 宣告的最低版本檢查 | 每次推送 |
| Android | Linux | 用 NDK 建 `libtr_ffi.so`（arm64-v8a、x86_64），Gradle 跑單元測試、組 debug APK | 每次推送 |
| Android 模擬器截圖 | Linux | 把 APK 裝進模擬器、啟動、截第一個畫面 | 手動觸發，或提交訊息含 `[ci shot]` |
| iOS | macOS | XcodeGen 產生專案、跑單元測試、建 Rust 靜態函式庫、建模擬器用的 App（不簽章）、啟動、截第一個畫面 | 手動觸發，或提交訊息含 `[ci ios]` |

只改文件（`*.md`、`docs/`、`tools/showcase/`、`LICENSE`）的推送不會觸發；提交訊息含 `[skip ci]` 也不會。
macOS 的機器計費倍率比 Linux 高，所以 iOS 那一項不是每次都跑。
Android 那一項不把 Gradle wrapper 放進版本庫：它用機器上的 Gradle 在空目錄產生 8.9 的 wrapper 再拿來用。

## 檢查過和沒檢查過的

檢查過（Linux x86_64 桌面）：

- 上面「在桌面上建置和測試」那幾個 `cargo` 指令。
- `include/taildesk_ffi.h` 用 C11 編譯器做過語法檢查。
- 封包格式、輸入狀態機、SPS 解析、座標換算、重連間隔、解碼器的判斷邏輯、C API 的執行緒安全，各有單元測試。

檢查過（GitHub Actions，2026-12-16，提交 `e1e8f53` 和 `21237d4` 的兩輪）：

- Android：`cargo ndk` 用 NDK 建出 arm64-v8a 和 x86_64 的 `libtr_ffi.so`，匯出的 JNI 符號是 20 個，和 `NativeBridge.kt` 的 `external fun` 數量相同；
  `testDebugUnitTest` 的 68 個測試通過；`assembleDebug` 組出 debug APK，裡面有兩個 ABI 的 `libtr_ffi.so`。
- iOS：XcodeGen 2.49.0 讀得懂 `project.yml`；Xcode 16.4 上 `TailDeskTests` 的 27 個測試通過；
  `tr-ffi` 對 `aarch64-apple-ios-sim` 建出靜態函式庫；`TailDesk` 對模擬器建置並連結成功（不簽章）；
  App 在 iPhone 模擬器上啟動，15 秒後行程還在。
- Android 模擬器（Android 14，API 34，x86_64）：debug APK 裝得上去，`MainActivity` 冷啟動成功並停在前景，12 秒後行程還在，logcat 裡沒有 FATAL。

沒檢查過：

- **沒有對真的主機連過線。** `desktop-smoke` 和兩個 App 都沒有對 TailRemote 主機跑過，所以訊號交換、WebRTC 連線、影像解碼、輸入送達，全部沒有實測。
- 沒有在實體裝置上跑過。模擬器上只確認了 App 開得起來、第一個畫面出得來，沒有操作過畫面。
- iOS：沒有對實機的編譯目標（`aarch64-apple-ios`）建置過，沒有簽章過。連結設定裡的 `-lresolv` 可能是多的（見 `ios/README.md`）。
- Android：`libtr_ffi.so` 是否符合 16 KB 分頁的對齊要求沒有檢查過；release 版和簽章沒有做過。
- 連線中斷的偵測和重連：只測了判斷用的純函式，沒有對真的網路中斷測過。
- 主機是 Linux 時把文字拆成按鍵送出：對照表是這個專案自己寫的美式鍵盤配置，沒有對主機驗證過。
