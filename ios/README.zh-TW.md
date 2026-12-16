# TailDesk iOS

[English](README.md) · 繁體中文

`taildesk-mobile` 的 iOS 這一層：UIKit 寫的 App（連線頁、工作階段頁、設定），Rust 核心（`crates/tr-ffi`）經由 C 介面
`include/taildesk_ffi.h` 連結進來。

**現況：在雲端的模擬器上建置、啟動過，也在模擬器裡對真的 TailRemote v2.1.0 主機用 Direct 模式連過線，觸控和鍵盤輸入在主機那邊驗過（同一台雲端 Mac，細節在最上層 README 的「檢查過和沒檢查過的」）；沒有簽章、沒有上過實機。**
GitHub Actions 的 macOS 機器（`.github/workflows/ci.yml`，2026-12-16，提交 `e113796` 和 `d4666a9` 的兩輪，Xcode 16.4、XcodeGen 2.49.0）上：
`project.yml` 產生得出專案，`TailDeskTests` 的 27 個測試通過，`tr-ffi` 對 `aarch64-apple-ios-sim` 建出靜態函式庫，
`TailDesk` 對模擬器建置並連結成功（`CODE_SIGNING_ALLOWED=NO`），App 在 iPhone 模擬器上啟動、15 秒後行程還在。
沒有對實機的編譯目標（`aarch64-apple-ios`）建置過。對真主機（提交 `53f491a`）由 UI 測試注入了單指拖曳、輕點、雙指輕點、長按拖曳、雙指平移、Esc 鍵和鍵盤打字，主機都收到了；沒有手指碰過螢幕，真的網路中斷之後的重連也沒有測過。
這兩輪之後加的深色介面、按鍵列、設定和示範模式，在提交 `0ca23d8` 那一輪建置過：`TailDeskTests` 的 33 個測試通過，App 用示範參數把八個畫面各開一次，行程都還在；截圖在 `docs/showcase/raw/ios-*.png`。提交 `97fff0b` 那一輪用英文介面把八個畫面重新截過。

## 內容

| 路徑 | 內容 |
|---|---|
| `project.yml` | XcodeGen 的專案描述（Xcode 專案檔不放進版本控制） |
| `TailDesk/AppDelegate.swift` | App 進入點和 SceneDelegate |
| `TailDesk/MainViewController.swift` | 主畫面，兩頁互相淡入淡出：連線頁（主機位址、權杖、連線、設定、示範模式）和工作階段頁（頂端列、遠端畫面、特殊按鍵列、文字列） |
| `TailDesk/Theme.swift` | 顏色、圓角、字級、動畫時間，和共用的按鈕、輸入框 |
| `TailDesk/KeyRowView.swift` | 特殊按鍵列（Esc、Tab、修飾鍵、方向鍵、F1 到 F12） |
| `TailDesk/SettingsViewController.swift`、`TailDesk/AppSettings.swift` | 設定頁和它存在 `UserDefaults` 的值（鍵名以 `taildesk.` 開頭，不存任何機密） |
| `TailDesk/DemoMode.swift` | 示範模式：不連網路，畫面是 App 自己畫的測試圖樣，頂端列一直標著「示範模式」。啟動參數 `-demo <connect\|error\|connecting\|reconnecting\|unstable\|session\|keys\|settings>` |
| `TailDesk/PerfProbe.swift` | 量測用：`-demo` 啟動時把啟動到第一個畫面的時間寫到 Documents 的 `perf-probe.txt`；加 `-perfProbe 1` 另外跑約 4 秒的動畫並記錄每一格的間隔 |
| `TailDesk/SessionController.swift` | 管一個工作階段從頭到尾；所有 `tr_session_*` 呼叫都在這個檔案的 `NativeSession` 裡 |
| `TailDesk/SessionDecisions.swift` | 「遇到什麼事、下一步做什麼」的判斷，不依賴 UIKit |
| `TailDesk/VideoDecoderPipeline.swift` | VideoToolbox 解碼，畫到 `AVSampleBufferDisplayLayer` |
| `TailDesk/RemoteSessionView.swift` | 觸控板式的游標和手勢，以及點擊、拖曳、捲動的回饋圖層 |
| `TailDesk/TailRemoteApiClient.swift` | 主機的 HTTP 信令 |
| `TailDesk/TailscaleNetProbe.swift` | 找這台裝置的 Tailscale 位址 |
| `TailDesk/Info.plist`、`TailDesk/TailDesk-Bridging-Header.h` | App 設定、讓 Swift 看到 C 標頭檔 |
| `TailDeskTests/SessionDecisionsTests.swift` | `SessionDecisions.swift` 的 XCTest |

## 建置

需要一台 Mac，裝好 Xcode、Rust（含 iOS 的編譯目標）和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。
核心用到的加密函式庫有 C 和組合語言（見根目錄 README 的「加密後端」），所以要有 Xcode 的命令列工具；
GitHub 的 macOS 機器上除了 Xcode、Rust 和 XcodeGen 沒有另外裝東西就建得過。

```bash
# 1. 在 repo 根目錄建 Rust 核心的靜態函式庫
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
cargo build -p tr-ffi --release --target aarch64-apple-ios        # 實機
cargo build -p tr-ffi --release --target aarch64-apple-ios-sim    # 模擬器（Apple 晶片的 Mac）

# 2. 產生 Xcode 專案
cd ios
xcodegen generate
open TailDesk.xcodeproj
```

在 Xcode 裡選自己的簽署 team、把 `com.example.taildesk` 換成自己的 bundle identifier，然後建置 `TailDesk`。
這兩項刻意不寫進 `project.yml`。

模擬器沒有硬體 HEVC 解碼，會用 H.264；Serve 模式需要這台裝置本身有 Tailscale 位址，模擬器上多半沒有。

### 連結設定

`project.yml` 用完整路徑連結 `target/<目標>/release/libtr_ffi.a`。同一個目錄裡還有 `libtr_ffi.dylib`
（crate 同時產生兩種），寫 `-ltr_ffi` 會先挑到 dylib，所以不這樣寫。

除了靜態函式庫本身，另外加了 `Security.framework`、`-lresolv`、`-liconv`。這三項是照 Rust 標準函式庫在
Apple 平台上常見的需求寫的。模擬器的建置用這個設定連結成功；當時 `--print native-static-libs` 印的是
`-liconv -lSystem -lc -lm`，沒有 `-lresolv`，所以 `-lresolv` 可能是多的（留著沒有造成錯誤）。實機目標的清單沒有看過，用這個指令看：

```bash
cargo rustc -p tr-ffi --release --target aarch64-apple-ios --crate-type staticlib -- --print native-static-libs
```

### 測試

```bash
xcodebuild test -project TailDesk.xcodeproj -scheme TailDeskTests \
  -destination 'platform=iOS Simulator,name=<模擬器名稱>'
```

測試 target 只編 `SessionDecisions.swift` 和測試本身，不需要 App，也不需要 Rust 函式庫。最早那兩輪跑的是當時的 27 個測試；之後加了 6 個（修飾鍵狀態、指標速度），提交 `0ca23d8` 那一輪 33 個都通過。

## 使用

- **Serve 模式**：填主機顯示的 `https://…` 網址，不用權杖。這台裝置的 Tailscale 要先連上。
- **Direct 模式**：填 `http://IP位址:連接埠`，再填主機顯示的權杖。請填 IP 位址，不要填網域名稱（原因見下面）。

連上之後：單指移動是移游標，點一下是左鍵，按住約 0.4 秒後移動是拖曳，兩指碰一下是右鍵，兩指移動是捲動。
下方的輸入列按「送出」會把文字打到主機上；輸入列是空的時候「送出」是 Enter。
主機是 Windows 時會多一顆 Ctrl+Alt+Del。

## 選定的預設值

| 項目 | 值 | 說明 |
|---|---|---|
| 最低系統版本 | iOS 15.0 | 用到 `URLSession` 的 async API 和 `keyboardLayoutGuide` |
| Swift 語言模式 | 5 | 沒有開嚴格的並行檢查 |
| App 生命週期 | UIScene | scene 的設定在程式裡給，`Info.plist` 只宣告不支援多視窗 |
| 畫面要求 | 60 fps、最高 25 Mbps、不要聲音 | 寬高是螢幕的實體像素，長邊當寬 |
| 編碼格式 | 主機和裝置都支援就用 HEVC，否則 H.264 | level 取裝得下要求畫面的最低一級，最高 5.1；是照畫面大小推的，不是問出來的解碼能力 |
| HEVC 解不出來 | DELETE 工作階段，改用 H.264 重新 offer，一次連線只做一次 | 之後的重連也用 H.264 |
| 還沒有畫面就解碼失敗 | 要關鍵幀再試，連續 3 次就停 | 3 是自己取的 |
| 等第一張畫面 | 20 秒 | 自己取的。核心不回報送不出去的封包，所以要有期限 |
| 排隊等解碼的幀 | 最多 30 張，超過就丟到下一張關鍵幀 | 自己取的 |
| 第一次連線失敗 | 不自動重試，直接顯示原因 | |
| 看過畫面之後斷線 | 自動重連，間隔和放棄的時間由核心的 `tr_reconnect_delay_ms` 決定 | 每次都是新的 prepare 和 offer，舊的工作階段會 DELETE、舊的 handle 會 destroy |
| 401 | 停下來，回到輸入權杖 | 不重試錯的權杖 |
| 403、409、429、其他 4xx | 停下來並顯示原因 | |
| 404 | 重讀 status 再試一次，還是 404 就停 | |
| 權杖 | 只放在記憶體 | 沒有存進 Keychain，每次開 App 要重新輸入 |
| Cookie | 只放在這次連線的 `URLSession`（ephemeral）裡 | |

## App Transport Security 和區域網路權限

Direct 模式是對 `http://位址:連接埠` 發請求（沒有 TLS），iOS 預設會擋。`Info.plist` 只開了
`NSAllowsLocalNetworking`，沒有用 `NSAllowsArbitraryLoads`，也沒有列任何例外網域：

- 照 Apple 的說明，這一項放行的是 IP 位址、沒有網域的主機名稱和 `.local` 名稱。
  **沒有在裝置上驗證過**，尤其是 Tailscale 的 100.x 位址算不算在內。
- 有完整網域名稱的 `http://` 網址仍然會被擋。ATS 的例外網域要逐一寫在 `Info.plist` 裡，而每個人的
  tailnet 名稱不同，沒有辦法事先列出來；要放行就只能整個關掉 ATS，所以沒有這樣做。
- Serve 模式是 HTTPS，不需要任何例外。

`NSLocalNetworkUsageDescription` 有填：Direct 模式連到同一個區域網路的主機時，iOS 會問使用者要不要允許。
使用者拒絕的話，HTTP 請求會失敗；影像那條 UDP 則是送不出去也不會報錯，所以畫面上會是「等不到主機的回應」。
經由 Tailscale 的流量不需要這個權限。沒有用 Bonjour，所以沒有 `NSBonjourServices`。

## 已知沒確認的地方

- `AVSampleBufferDisplayLayer.isReadyForDisplay` 和 `kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder`
  各自從哪一版 iOS 開始有，是憑印象寫的（17.4 和 17.0），用 `#available` 包著。
- App 進背景後 iOS 會暫停程式，連線會斷；回到前景時靠重連接回來，沒有做背景保持連線。
- 兩指碰一下，手指沒移動就放開時才送出右鍵；兩指一移動就算捲動，不送右鍵（提交 `2af682b` 改的；之前是兩指一碰下去就立刻送右鍵）。
- 游標形狀只處理了 `text`（畫成直線）和 `none`（變淡），其他都畫成箭頭。
- 沒有實體鍵盤、剪貼簿、聲音、多螢幕切換。修飾鍵只有畫面上按鍵列的 Ctrl、Alt、Shift、Meta（點一下按住，送出下一個鍵或文字後放開）。
