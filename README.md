# taildesk-mobile

TailRemote v2.1.0 主機的手機用戶端。核心用 Rust 寫，Android（Kotlin）和 iOS（Swift）各有一層薄殼。
授權是 AGPL-3.0（只有第 3 版，`AGPL-3.0-only`），全文在 [LICENSE](LICENSE)；協定來源和注意事項見 [NOTICE.md](NOTICE.md)。

## 展示

![TailDesk：Android 連線頁、iOS 特殊鍵列、Android 遠端畫面的模擬器截圖](docs/showcase/hero.png)

**下面每一張手機畫面都是模擬器上的真截圖**，在 GitHub Actions 的機器上由模擬器自己的截圖指令存下來，內容沒有修過；
圖上的外框、底色和說明文字是用 `tools/showcase/make_gallery.py` 排上去的。
**這個專案還沒有對真的主機連過線，也沒有在實體手機上跑過。** 所以遠端畫面那幾張用的是 App 內建的示範模式：
畫面上的測試圖樣是 App 自己在本機畫的，不經過網路、不送出任何輸入，圖樣上也寫著「示範畫面：沒有連到主機」。
連線中、重新連線中、連線不穩這幾個狀態，也是示範模式直接切出來給人看版面的，不是真的連線過程。

### Android

![Android 的八個畫面：連線頁、連線失敗的訊息、連線中、重新連線中、連線不穩、遠端畫面、特殊鍵列、設定](docs/showcase/android-screens.png)

Android 14（API 34，x86_64）模擬器，提交 `0ca23d8` 的 debug APK。

### iOS

![iOS 的八個畫面：連線頁、連線失敗的訊息、連線中、重新連線中、連線不穩、遠端畫面、特殊鍵列、設定](docs/showcase/ios-screens.png)

iPhone 模擬器（Xcode 16.4），提交 `0ca23d8` 的不簽章建置。

### 橫放

![Android 橫放時的遠端畫面（示範模式）](docs/showcase/landscape.png)

這一張是前一輪（提交 `640b2c0`）截的，那之後 Android 的程式沒有再改。模擬器的轉向指令不是每次都生效，所以橫放只有這一張；iOS 的橫放沒有截過。

### 輪播

![同一批截圖的輪播](docs/showcase/tour.gif)

這是把上面的**靜止截圖**一張一張接起來的輪播，**不是錄影**，轉場和手勢的動畫在這裡看不到。

### 流暢度（模擬器上粗量）

| 項目 | Android 模擬器 | iOS 模擬器 |
|---|---|---|
| 冷啟動到第一個畫面，三次 | 4014、2828、2358 ms（`am start -W` 的 TotalTime） | 300、341、301 ms（行程啟動到第一幀） |
| 示範模式下的幀時間 | 91 幀，中位數 109 ms，第 90 百分位 150 ms（`dumpsys gfxinfo`，中間用指令滑動畫面） | 每次 250 幀，平均 16.67 ms，超過 25 ms 的 0 幀（顯示更新回呼的間隔） |

這些數字**只能粗看**：Android 那台模擬器沒有 GPU、用軟體繪圖，量到的慢分不出是 App 還是模擬器；iOS 模擬器跑在雲端的 Mac 上，不代表手機。
量的是示範模式（本機畫的圖樣），**不是真的影像解碼路徑**。實體手機和真主機上的延遲、掉幀都沒有量過。
數字出自提交 `0ca23d8` 那一輪 GitHub Actions。

### 測試輸出

`cargo test --workspace` 在 Linux x86_64 上的輸出原文在 [docs/showcase/terminal-tests.txt](docs/showcase/terminal-tests.txt)（91 個測試通過，介面重做之前存的，Rust 的部分之後沒有改）。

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
| Android 模擬器截圖 | Linux | 把 APK 裝進模擬器，用示範參數截每個畫面，粗量啟動時間和幀時間 | 手動觸發，或提交訊息含 `[ci shot]` |
| iOS | macOS | XcodeGen 產生專案、跑單元測試、建 Rust 靜態函式庫、建模擬器用的 App（不簽章）、用示範參數截每個畫面、粗量啟動時間和幀時間 | 手動觸發，或提交訊息含 `[ci ios]` |

只改文件（`*.md`、`docs/`、`tools/showcase/`、`LICENSE`）的推送不會觸發；提交訊息含 `[skip ci]` 也不會。
macOS 的機器計費倍率比 Linux 高，所以 iOS 那一項不是每次都跑。
Android 那一項不把 Gradle wrapper 放進版本庫：它用機器上的 Gradle 在空目錄產生 8.9 的 wrapper 再拿來用。

## 檢查過和沒檢查過的

檢查過（Linux x86_64 桌面）：

- 上面「在桌面上建置和測試」那幾個 `cargo` 指令。
- `include/taildesk_ffi.h` 用 C11 編譯器做過語法檢查。
- 封包格式、輸入狀態機、SPS 解析、座標換算、重連間隔、解碼器的判斷邏輯、C API 的執行緒安全，各有單元測試。

公開之前提交歷史改寫過一次：只換了第一個提交上的信箱，檔案內容沒有變。這份文件裡的提交編號是改寫之後的；當時那幾輪 GitHub Actions 的紀錄已經刪掉，在網頁上查不到。

檢查過（GitHub Actions，2026-12-16，提交 `e113796` 和 `d4666a9` 的兩輪）：

- Android：`cargo ndk` 用 NDK 建出 arm64-v8a 和 x86_64 的 `libtr_ffi.so`，匯出的 JNI 符號是 20 個，和 `NativeBridge.kt` 的 `external fun` 數量相同；
  `testDebugUnitTest` 的 68 個測試通過；`assembleDebug` 組出 debug APK，裡面有兩個 ABI 的 `libtr_ffi.so`。
- iOS：XcodeGen 2.49.0 讀得懂 `project.yml`；Xcode 16.4 上 `TailDeskTests` 的 27 個測試通過；
  `tr-ffi` 對 `aarch64-apple-ios-sim` 建出靜態函式庫；`TailDesk` 對模擬器建置並連結成功（不簽章）；
  App 在 iPhone 模擬器上啟動，15 秒後行程還在。
- Android 模擬器（Android 14，API 34，x86_64）：debug APK 裝得上去，`MainActivity` 冷啟動成功並停在前景，12 秒後行程還在，logcat 裡沒有 FATAL。

介面重做之後再檢查過（GitHub Actions，2026-12-16，提交 `0ca23d8`，四項工作都通過）：

- Android：`testDebugUnitTest` 的 79 個測試通過，`assembleDebug` 組出 debug APK。
- iOS：`TailDeskTests` 的 33 個測試通過，`TailDesk` 對模擬器建置並連結成功（不簽章）。
- 兩邊的模擬器：用示範參數把連線頁、連線失敗的訊息、連線中、重新連線中、連線不穩、遠端畫面、特殊鍵列、設定八個畫面各開一次，每次行程都還在，Android 的 logcat 裡沒有 FATAL。
  這只確認畫面出得來，**沒有人在畫面上實際操作過手勢和按鍵**（Android 量幀時間時用指令滑過幾下）。

沒檢查過：

- **沒有對真的主機連過線。** `desktop-smoke` 和兩個 App 都沒有對 TailRemote 主機跑過，所以訊號交換、WebRTC 連線、影像解碼、輸入送達，全部沒有實測。
- 沒有在實體裝置上跑過。模擬器上只確認了 App 開得起來、各個畫面出得來；轉場、手勢回饋、觸覺回饋順不順，沒有人實際用過。
- iOS：沒有對實機的編譯目標（`aarch64-apple-ios`）建置過，沒有簽章過。連結設定裡的 `-lresolv` 可能是多的（見 `ios/README.md`）。
- Android：`libtr_ffi.so` 是否符合 16 KB 分頁的對齊要求沒有檢查過；release 版和簽章沒有做過。
- 連線中斷的偵測和重連：只測了判斷用的純函式，沒有對真的網路中斷測過。
- 主機是 Linux 時把文字拆成按鍵送出：對照表是這個專案自己寫的美式鍵盤配置，沒有對主機驗證過。
