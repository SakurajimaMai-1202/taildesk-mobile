// 真主機測試：在模擬器上用「真的觸控」操作遠端畫面，主機那邊有一個監看視窗記下收到的事件。
//
// 這個測試不是給一般的 `xcodebuild test` 跑的：沒有設定就整個略過（XCTSkip）。
// 設定由 tools/realhost/mac-ios.sh 給，兩條路擇一：
//   * 環境變數（xcodebuild 前面加 TEST_RUNNER_ 開頭，傳進來時開頭會被拿掉）：
//       TD_MARKER_DIR、TD_CONNECT_ADDRESS、TD_CONNECT_TOKEN、TD_HOOK_TEXT、TD_PANEL_TEXT、TD_PANEL_TEXT_2
//   * 環境變數沒傳到時，讀 /tmp/taildesk-uitest-config.json（腳本寫的，權限 600，跑完就刪）
// 位址和 token 都不在版本庫裡，也不會出現在 xcodebuild 的指令列上。
//
// 跟腳本怎麼對時：
//   * 測試在 TD_MARKER_DIR 裡寫 `<名字>.marker`，腳本看到之後截圖、做事，再寫 `<名字>.ack`，測試才往下走
//   * 腳本讀 App 的 connect-trace.txt，連上了就寫 connected.flag，失敗寫 failed.flag，
//     App 自己送出啟動參數的那段文字之後寫 hooktext.flag
//   * 每個手勢前後的時間記在 steps.jsonl（Unix 秒，跟主機監看視窗的記錄檔同一個時鐘），
//     腳本拿這兩個時間去對監看視窗的記錄
//
// 找畫面上的東西不靠介面語言：用座標、元件種類和左右順序；按鍵列的 "Escape" 是程式裡寫死的英文無障礙名稱，
// 遠端畫面的名字是 remote_session（accessibilityIdentifier）。
// 多指手勢（雙指點一下、雙指一起移動）用合成的觸控事件，原因寫在「多指手勢」那一段。
// 觸控對應（單指移動＝游標、點一下＝左鍵、雙指點一下＝右鍵、長按再拖＝按住左鍵拖、雙指移動＝滾輪）
// 寫在 ios/TailDesk/RemoteSessionView.swift。
//
// 這個檔案沒有在 Mac 上編譯過（寫的時候手邊沒有 Xcode），第一次是在 CI 的 runner 上編譯。

import Foundation
import ObjectiveC
import XCTest

final class TouchOnRealHostTests: XCTestCase {
    private struct Config {
        let markerDir: URL
        let address: String
        let token: String
        let hookText: String
        let panelText: String
        let panelText2: String
        let source: String
    }

    private static let fallbackConfigPath = "/tmp/taildesk-uitest-config.json"

    private var app: XCUIApplication!
    private var markerDir: URL?
    private var steps: [[String: Any]] = []

    override func setUp() {
        super.setUp()
        // 單一步驟失敗要記下來繼續跑，不要整個停掉：後面的步驟各自有結果
        continueAfterFailure = true
    }

    override func tearDown() {
        // 後面腳本還要拍直向的示範畫面，一定要轉回來。
        // XCTest 在主執行緒呼叫 tearDown；新版 SDK 把 XCUIDevice 標成主執行緒專用，所以這樣包起來
        MainActor.assumeIsolated {
            XCUIDevice.shared.orientation = .portrait
        }
        super.tearDown()
    }

    // MARK: 設定

    private func loadConfig() -> Config? {
        let env: [String: String] = ProcessInfo.processInfo.environment
        var values: [String: String] = [:]
        var source = "environment"
        for key in ["TD_MARKER_DIR", "TD_CONNECT_ADDRESS", "TD_CONNECT_TOKEN", "TD_HOOK_TEXT", "TD_PANEL_TEXT", "TD_PANEL_TEXT_2"] {
            if let value = env[key], !value.isEmpty {
                values[key] = value
            }
        }
        if values["TD_MARKER_DIR"] == nil || values["TD_CONNECT_ADDRESS"] == nil {
            // 環境變數沒傳到（test-without-building 會不會帶 TEST_RUNNER_ 沒有文件保證），改讀腳本寫的檔案
            values = [:]
            source = "fallback file"
            let url = URL(fileURLWithPath: TouchOnRealHostTests.fallbackConfigPath)
            if let data = try? Data(contentsOf: url),
               let object = try? JSONSerialization.jsonObject(with: data),
               let dictionary = object as? [String: Any] {
                for (key, value) in dictionary {
                    if let text = value as? String, !text.isEmpty {
                        values[key] = text
                    }
                }
            }
        }
        guard let dir = values["TD_MARKER_DIR"], let address = values["TD_CONNECT_ADDRESS"] else {
            return nil
        }
        return Config(
            markerDir: URL(fileURLWithPath: dir, isDirectory: true),
            address: address,
            token: values["TD_CONNECT_TOKEN"] ?? "",
            hookText: values["TD_HOOK_TEXT"] ?? "Hello from TailDesk on iOS",
            panelText: values["TD_PANEL_TEXT"] ?? "Typed with the iPhone keyboard 42",
            panelText2: values["TD_PANEL_TEXT_2"] ?? "Typed again from the phone",
            source: source
        )
    }

    // MARK: 跟腳本對時

    private func now() -> Double {
        return Date().timeIntervalSince1970
    }

    private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    private func fileExists(_ name: String) -> Bool {
        guard let dir = markerDir else { return false }
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path)
    }

    private func waitForFile(_ name: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if fileExists(name) { return true }
            pause(0.1)
        }
        return fileExists(name)
    }

    /// 寫一個標記，等腳本做完它的事（截圖之類）再回來。等不到也往下走，只記一筆
    private func mark(_ name: String, timeout: TimeInterval = 15) {
        guard let dir = markerDir else { return }
        let marker = dir.appendingPathComponent(name + ".marker")
        try? Data().write(to: marker)
        if !waitForFile(name + ".ack", timeout: timeout) {
            record(step: "marker " + name, t0: now(), t1: now(), ok: false, note: "no ack within \(Int(timeout)) s")
        }
    }

    private func record(step: String, t0: Double, t1: Double, ok: Bool, note: String) {
        steps.append(["step": step, "t0": t0, "t1": t1, "ok": ok, "note": note])
        guard let dir = markerDir else { return }
        var text = ""
        for entry in steps {
            if let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]),
               let line = String(data: data, encoding: .utf8) {
                text += line + "\n"
            }
        }
        try? text.write(to: dir.appendingPathComponent("steps.jsonl"), atomically: true, encoding: .utf8)
    }

    /// 做一個手勢並記下前後的時間。settle 是手勢做完之後等事件傳到主機的時間，算在這一步裡面
    @MainActor
    private func step(_ name: String, settle: TimeInterval = 0.7, _ body: () -> String) {
        let t0 = now()
        let note = body()
        pause(settle)
        let failed: Bool = note.hasPrefix("skipped") || note.hasPrefix("failed")
        record(step: name, t0: t0, t1: now(), ok: !failed, note: note)
    }

    // MARK: 找畫面上的東西（不靠文字）
    // 新版 SDK 的 XCUIApplication、XCUIElement 這些是主執行緒專用，所以用到它們的方法都標 @MainActor
    // （Xcode 16 的 UI 測試範本也是在測試方法上標這個）

    @MainActor
    private func flatten(_ snapshot: XCUIElementSnapshot, into list: inout [XCUIElementSnapshot]) {
        list.append(snapshot)
        for child in snapshot.children {
            flatten(child, into: &list)
        }
    }

    /// 整個畫面的元件，一次抓回來（比一個一個問快很多）
    @MainActor
    private func elements() -> (root: CGRect, all: [XCUIElementSnapshot]) {
        guard let root = try? app.snapshot() else {
            return (.zero, [])
        }
        var list: [XCUIElementSnapshot] = []
        flatten(root, into: &list)
        return (root.frame, list)
    }

    @MainActor
    private func coordinate(at point: CGPoint) -> XCUICoordinate {
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        return origin.withOffset(CGVector(dx: point.x, dy: point.y))
    }

    /// 上方工具列的按鈕，由左到右。最右邊是「中斷」，它左邊那顆是鍵盤鈕
    @MainActor
    private func topBarButtons() -> [CGRect] {
        let found = elements()
        let limit: CGFloat = found.root.minY + 150
        var frames: [CGRect] = []
        for element in found.all where element.elementType == .button {
            let frame = element.frame
            if frame.width >= 20, frame.height >= 20, frame.midY < limit, found.root.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                frames.append(frame)
            }
        }
        frames.sort { $0.midX < $1.midX }
        return frames
    }

    /// 工作階段頁下方的文字欄（整頁只有這一個一般文字欄；連線頁藏起來之後不在樹裡）
    @MainActor
    private func panelTextFieldCenter() -> CGPoint? {
        let found = elements()
        var best: CGRect?
        for element in found.all where element.elementType == .textField {
            let frame = element.frame
            if frame.width < 40 || frame.height < 16 { continue }
            if !found.root.contains(CGPoint(x: frame.midX, y: frame.midY)) { continue }
            if best == nil || frame.minY > (best?.minY ?? 0) {
                best = frame
            }
        }
        guard let frame = best else { return nil }
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    @MainActor
    private func waitUntilHittable(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists && element.isHittable { return true }
            pause(0.2)
        }
        return element.exists && element.isHittable
    }

    // MARK: 多指手勢
    // XCUITest 公開的多指手勢（twoFingerTap、pinch）對著 XCUIApplication 做的時候，在這個畫面上算不出座標：
    //   "Failed to unable to compute coordinates for gesture after 5 attempts"
    // 而且這種失敗會直接中止整個測試（continueAfterFailure 管不到）。
    // 所以多指手勢改用 XCTest 自己合成觸控事件的那一層（XCPointerEventPath、XCSynthesizedEventRecord，
    // Appium 的 WebDriverAgent 也是用這兩個類別做多指手勢）。它們不是公開 API，所以每一步都先問有沒有，
    // 沒有就回報原因，不會讓測試當掉；這段只在測試 target 裡，不會進 App。

    private typealias AllocFn = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
    private typealias PathInitFn = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Unmanaged<AnyObject>?
    private typealias PathMoveFn = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Void
    private typealias PathLiftFn = @convention(c) (AnyObject, Selector, Double) -> Void
    private typealias RecordInitFn = @convention(c) (AnyObject, Selector, NSString, Int) -> Unmanaged<AnyObject>?
    private typealias RecordAddFn = @convention(c) (AnyObject, Selector, AnyObject) -> Void
    private typealias RecordSynthFn = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool

    private func allocate(_ cls: AnyClass) -> AnyObject? {
        let selector = NSSelectorFromString("alloc")
        guard let method = class_getClassMethod(cls, selector) else { return nil }
        let fn = unsafeBitCast(method_getImplementation(method), to: AllocFn.self)
        // 故意不交給 ARC 管（takeUnretainedValue）：測試裡漏幾個小物件沒關係，多放一次會當掉
        return fn(cls, selector)?.takeUnretainedValue()
    }

    private func implementation(_ cls: AnyClass, _ name: String) -> (Selector, IMP)? {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(cls, selector) else { return nil }
        return (selector, method_getImplementation(method))
    }

    /// 合成一個多指手勢。fingers 裡每一根手指是一串（時間、螢幕座標），第一點落下、中間移動、最後一點的時間抬起。
    /// 回傳 nil 代表送出去了，否則是原因（"failed: ..."）
    @MainActor
    private func synthesize(name: String, fingers: [[(Double, CGPoint)]]) -> String? {
        guard let pathClass: AnyClass = NSClassFromString("XCPointerEventPath"),
              let recordClass: AnyClass = NSClassFromString("XCSynthesizedEventRecord") else {
            return "failed: XCPointerEventPath / XCSynthesizedEventRecord not found in this XCTest"
        }
        guard let pathInit = implementation(pathClass, "initForTouchAtPoint:offset:"),
              let pathMove = implementation(pathClass, "moveToPoint:atOffset:"),
              let pathLift = implementation(pathClass, "liftUpAtOffset:"),
              let recordInit = implementation(recordClass, "initWithName:interfaceOrientation:"),
              let recordAdd = implementation(recordClass, "addPointerEventPath:") else {
            return "failed: the event synthesis classes do not have the expected methods"
        }
        let pathInitFn = unsafeBitCast(pathInit.1, to: PathInitFn.self)
        let pathMoveFn = unsafeBitCast(pathMove.1, to: PathMoveFn.self)
        let pathLiftFn = unsafeBitCast(pathLift.1, to: PathLiftFn.self)
        let recordInitFn = unsafeBitCast(recordInit.1, to: RecordInitFn.self)
        let recordAddFn = unsafeBitCast(recordAdd.1, to: RecordAddFn.self)

        guard let rawRecord = allocate(recordClass),
              // 1 = UIInterfaceOrientation.portrait；多指手勢只在直向做
              let record = recordInitFn(rawRecord, recordInit.0, name as NSString, 1)?.takeUnretainedValue() else {
            return "failed: could not create the event record"
        }
        for finger in fingers {
            guard let first = finger.first, let last = finger.last else { continue }
            guard let rawPath = allocate(pathClass),
                  let path = pathInitFn(rawPath, pathInit.0, first.1, first.0)?.takeUnretainedValue() else {
                return "failed: could not create a touch path"
            }
            for sample in finger.dropFirst() {
                pathMoveFn(path, pathMove.0, sample.1, sample.0)
            }
            pathLiftFn(path, pathLift.0, last.0 + 0.02)
            recordAddFn(record, recordAdd.0, path)
        }
        // 送出去有兩條路，先試事件紀錄自己的 synthesizeWithError:，沒有或失敗再交給裝置的事件合成器
        var firstProblem = "XCSynthesizedEventRecord has no synthesizeWithError:"
        if let recordSynth = implementation(recordClass, "synthesizeWithError:") {
            let recordSynthFn = unsafeBitCast(recordSynth.1, to: RecordSynthFn.self)
            var error: NSError?
            if recordSynthFn(record, recordSynth.0, &error) { return nil }
            firstProblem = "synthesizeWithError: returned false (" + (error?.localizedDescription ?? "no error") + ")"
        }
        if let secondProblem = synthesizeThroughDevice(record) {
            return "failed: " + firstProblem + "; " + secondProblem
        }
        return nil
    }

    private final class Flag: @unchecked Sendable {
        var done = false
        var ok = false
    }

    /// 第二條路：[[XCUIDevice sharedDevice] eventSynthesizer] synthesizeEvent:completion:
    @MainActor
    private func synthesizeThroughDevice(_ record: AnyObject) -> String? {
        let device: NSObject = XCUIDevice.shared
        let getter = NSSelectorFromString("eventSynthesizer")
        guard device.responds(to: getter),
              let synthesizer = device.perform(getter)?.takeUnretainedValue() as? NSObject else {
            return "XCUIDevice has no eventSynthesizer"
        }
        let selector = NSSelectorFromString("synthesizeEvent:completion:")
        guard synthesizer.responds(to: selector) else {
            return "the event synthesizer has no synthesizeEvent:completion:"
        }
        let flag = Flag()
        // 第二個參數是 NSError：當成不透明的指標收下、不去碰它，有沒有錯只看它是不是空的。
        // 這個 block 可能在別的執行緒被叫到，所以標 @Sendable，不跟著主執行緒走
        let completion: @convention(block) @Sendable (Bool, UnsafeRawPointer?) -> Void = { _, error in
            flag.ok = (error == nil)
            flag.done = true
        }
        _ = synthesizer.perform(selector, with: record, with: unsafeBitCast(completion, to: AnyObject.self))
        let deadline = Date().addingTimeInterval(8)
        while !flag.done && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        if !flag.done { return "synthesizeEvent:completion: did not call back within 8 s" }
        if !flag.ok { return "synthesizeEvent:completion: reported failure" }
        return nil
    }

    /// 遠端畫面在螢幕上的位置（App 裡給它的名字是 remote_session）；找不到就用整個 App 的框
    @MainActor
    private func sessionFrame() -> CGRect {
        let element: XCUIElement = app.otherElements["remote_session"]
        if element.exists {
            let frame = element.frame
            if frame.width > 100, frame.height > 100 { return frame }
        }
        return app.frame
    }

    /// 雙指點一下：兩根手指同時落下、不動、80 毫秒後抬起
    @MainActor
    private func twoFingerTapSynth(at center: CGPoint) -> String? {
        let a = CGPoint(x: center.x - 28, y: center.y)
        let b = CGPoint(x: center.x + 28, y: center.y)
        return synthesize(name: "two finger tap", fingers: [[(0.0, a), (0.08, a)], [(0.0, b), (0.08, b)]])
    }

    /// 雙指一起往下移：這就是 App 的捲動手勢
    @MainActor
    private func twoFingerPanSynth(from center: CGPoint, dy: CGFloat) -> String? {
        var left: [(Double, CGPoint)] = []
        var right: [(Double, CGPoint)] = []
        let count = 12
        for i in 0...count {
            let t = 0.05 * Double(i)
            let y = center.y + dy * CGFloat(i) / CGFloat(count)
            left.append((t, CGPoint(x: center.x - 28, y: y)))
            right.append((t, CGPoint(x: center.x + 28, y: y)))
        }
        return synthesize(name: "two finger pan", fingers: [left, right])
    }

    // MARK: 測試本體

    @MainActor
    func testTouchOnRealHost() throws {
        guard let config = loadConfig() else {
            throw XCTSkip("no real-host configuration (TD_MARKER_DIR / TD_CONNECT_ADDRESS); this test only runs from tools/realhost/mac-ios.sh")
        }
        markerDir = config.markerDir
        try? FileManager.default.createDirectory(at: config.markerDir, withIntermediateDirectories: true)
        record(step: "config", t0: now(), t1: now(), ok: true, note: "config source: " + config.source)

        app = XCUIApplication(bundleIdentifier: "com.example.taildesk")
        // 啟動參數的那段文字晚一點才送：要等主機上的監看視窗開好、拿到鍵盤焦點
        app.launchArguments = [
            "-connectAddress", config.address,
            "-connectToken", config.token,
            "-connectType", config.hookText,
            "-connectTypeDelay", "9",
        ]
        app.launch()
        mark("01-connecting", timeout: 6)

        // 連上沒有：腳本從 App 的 connect-trace.txt 看
        var connected = false
        let deadline = Date().addingTimeInterval(40)
        while Date() < deadline {
            if fileExists("connected.flag") {
                connected = true
                break
            }
            if fileExists("failed.flag") { break }
            pause(0.1)
        }
        record(step: "connect", t0: now(), t1: now(), ok: connected, note: connected ? "connected" : "not connected")
        guard connected else {
            mark("done", timeout: 3)
            XCTFail("the app did not reach the connected state")
            return
        }

        // 腳本在這裡拍「剛連上」的畫面，然後才把監看視窗開起來
        mark("02-session", timeout: 25)

        // 游標從畫面正中央開始算，監看視窗也在主機螢幕正中央，所以點擊會落在它裡面。
        // 雙指點一下要當這次連線的第一個手勢再做一次（跟後面那次比較：見 RemoteSessionView 的 movedBeyondTap）
        let canvas: CGRect = sessionFrame()
        let canvasCenter = CGPoint(x: canvas.midX, y: canvas.minY + canvas.height * 0.45)
        record(step: "session_frame", t0: now(), t1: now(), ok: true,
               note: "remote view frame \(Int(canvas.minX)),\(Int(canvas.minY)) \(Int(canvas.width))x\(Int(canvas.height))")
        var synthWorks = true
        step("two_finger_tap_first") {
            if let why = twoFingerTapSynth(at: canvasCenter) {
                synthWorks = false
                return why
            }
            return "two-finger tap (synthesized touches), first gesture of the session"
        }

        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
        step("drag") {
            let end = start.withOffset(CGVector(dx: 30, dy: 20))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.05)
            return "one-finger drag by (30, 20) points"
        }

        step("tap") {
            start.tap()
            return "one-finger tap"
        }

        // App 自己（啟動參數）送的那段文字：等它送出，再多等一下讓字打完
        let hookStart = now()
        let hookSent: Bool = waitForFile("hooktext.flag", timeout: 16)
        pause(hookSent ? 1.0 : 0)
        record(step: "hook_text", t0: hookStart, t1: now(), ok: hookSent, note: hookSent ? "launch hook sent its text" : "skipped: the launch hook did not report sending")
        mark("03-hook-typed")

        step("two_finger_tap_after_tap") {
            guard synthWorks else { return "skipped: touch synthesis is not available" }
            if let why = twoFingerTapSynth(at: canvasCenter) { return why }
            return "two-finger tap (synthesized touches) after other gestures"
        }

        step("long_press_drag") {
            let from = start.withOffset(CGVector(dx: 30, dy: 20))
            from.press(forDuration: 0.8, thenDragTo: start, withVelocity: .slow, thenHoldForDuration: 0.1)
            return "press 0.8 s, then drag by (-30, -20) points"
        }

        // 雙指一起往下移 90 點：App 的捲動手勢，主機應該收到滾輪事件
        step("two_finger_pan", settle: 1.0) {
            guard synthWorks else { return "skipped: touch synthesis is not available" }
            if let why = twoFingerPanSynth(from: canvasCenter, dy: 90) { return why }
            return "two fingers moved down by 90 points together (synthesized touches)"
        }
        mark("04-pointer")

        // 打開按鍵列：鍵盤鈕是上方工具列右邊數來第二顆
        var keyboardPoint: CGPoint?
        let escapeKey: XCUIElement = app.buttons["Escape"]
        var panelOpen = false
        let bar: [CGRect] = topBarButtons()
        if bar.count >= 2 {
            let frame = bar[bar.count - 2]
            let point = CGPoint(x: frame.midX, y: frame.midY)
            keyboardPoint = point
            coordinate(at: point).tap()
            panelOpen = waitUntilHittable(escapeKey, timeout: 4)
        }
        let barNote: String = bar.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" }.joined(separator: " | ")
        record(step: "open_key_panel", t0: now(), t1: now(), ok: panelOpen, note: "top bar buttons: [" + barNote + "]")
        mark("05-keys")

        step("key_escape") {
            guard panelOpen else { return "skipped: key panel not open" }
            escapeKey.tap()
            return "tapped the Escape key in the key row"
        }

        var typedOne = false
        step("panel_text", settle: 1.2) {
            guard panelOpen else { return "skipped: key panel not open" }
            guard let field = panelTextFieldCenter() else { return "skipped: text field not found" }
            coordinate(at: field).tap()
            pause(0.6)
            app.typeText(config.panelText)
            app.typeText("\n")
            typedOne = true
            return "typed into the panel text field and pressed return"
        }
        // 腳本在這裡拍完照之後把監看視窗收起來，換 TextEdit 到前面
        mark("06-typed")

        step("panel_text_textedit", settle: 1.2) {
            guard typedOne else { return "skipped: first panel text was not typed" }
            // 鍵盤出來之後文字欄的位置變了，重新找一次
            guard let field = panelTextFieldCenter() else { return "skipped: text field not found" }
            coordinate(at: field).tap()
            pause(0.4)
            app.typeText(config.panelText2)
            app.typeText("\n")
            return "typed a second line and pressed return"
        }
        mark("07-textedit")

        // 收起按鍵列（同一顆鈕），轉橫向
        if panelOpen, let point = keyboardPoint {
            coordinate(at: point).tap()
            pause(0.5)
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        pause(1.5)
        record(step: "landscape", t0: now(), t1: now(), ok: true, note: "device orientation set to landscapeLeft")
        mark("08-landscape")

        step("landscape_drag") {
            let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = middle.withOffset(CGVector(dx: 40, dy: 0))
            middle.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.05)
            return "one-finger drag by (40, 0) points in landscape"
        }
        mark("09-landscape-later")

        XCUIDevice.shared.orientation = .portrait
        pause(0.8)

        // 合成觸控用不了的時候，最後才試公開的 API（對著遠端畫面這個元件，不是整個 App）。
        // 放最後是因為它失敗會中止測試；這時候監看視窗已經收起來了，這一步只看手勢做不做得出來
        if !synthWorks {
            let target: XCUIElement = app.otherElements["remote_session"]
            let found: Bool = target.exists
            record(step: "public_two_finger_tap_start", t0: now(), t1: now(), ok: found, note: found ? "remote_session element found" : "skipped: remote_session element not found")
            if found {
                target.twoFingerTap()
                record(step: "public_two_finger_tap", t0: now(), t1: now(), ok: true, note: "XCUIElement.twoFingerTap() on the remote view returned")
            }
        }
        mark("done", timeout: 5)
    }
}
