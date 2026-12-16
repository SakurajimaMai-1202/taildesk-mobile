# taildesk-mobile

TailRemote v2.1.0 主機的手機用戶端。核心用 Rust 寫，Android（Kotlin）和 iOS（Swift）各有一層薄殼。
授權是 AGPL-3.0（只有第 3 版，`AGPL-3.0-only`），全文在 [LICENSE](LICENSE)；協定來源和注意事項見 [NOTICE.md](NOTICE.md)。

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

兩個平台的專案設定檔都只是寫出來，沒有被 Gradle 或 XcodeGen／Xcode 讀過。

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

## 檢查過和沒檢查過的

檢查過（Linux x86_64 桌面）：

- 上面那幾個 `cargo` 指令。
- `include/taildesk_ffi.h` 用 C11 編譯器做過語法檢查。
- 封包格式、輸入狀態機、SPS 解析、座標換算、重連間隔、解碼器的判斷邏輯、C API 的執行緒安全，各有單元測試。

沒檢查過：

- Android：App 沒有編譯過（Gradle 一次都沒跑過），也沒有在裝置或模擬器上跑過。`libtr_ffi.so` 沒有用 NDK 建置過；
  Rust 這邊的 Android 模組（JNI 入口和 MediaCodec 那一層）只在 Linux 上用 `host-typecheck` 做過型別檢查。
  `scripts/build-all.sh` 裡的 `cargo ndk` 那一行也沒有執行過。
- iOS：App 沒有編譯過，也沒有在裝置或模擬器上跑過。`project.yml` 沒有給 XcodeGen 跑過，
  `tr-ffi` 沒有對 iOS 的編譯目標建置過，連結設定（`.a` 的路徑、`-lresolv`、`-liconv`）沒有實際連結過。
- 這一版的程式沒有對真的主機跑過 `desktop-smoke`。
- 連線中斷的偵測和重連：只測了判斷用的純函式，沒有對真的網路中斷測過。
- 主機是 Linux 時把文字拆成按鍵送出：對照表是這個專案自己寫的美式鍵盤配置，沒有對主機驗證過。
- Kotlin 和 Swift 那一側是照現在的 JNI／C API 介面寫的，但沒有和 Rust 核心一起編譯或連結過，對不對得上要等第一次真的建置才知道。
  Android 那一側在版本庫外面做過的局部檢查（JNI 名稱和簽名的比對等）寫在 `android/README.md`，不能代替建置；
  iOS 那一側的 Swift 沒有經過任何編譯器。
