import Darwin
import UIKit

/// 效能量測的腳本要操作的畫面（MainViewController 實作）
protocol PerfProbeHost: AnyObject {
    func perfProbeScrollKeys(toEnd: Bool, duration: TimeInterval)
    func perfProbePulse()
}

/// 自動化量測用的小工具，平常不會跑。
///
/// - 任何 `-demo <state>` 啟動：把「啟動到第一個畫面」的時間寫進 Documents/perf-probe.txt
/// - 再加上 `-perfProbe 1`（搭配 `-demo keys`）：跑大約 4 秒的固定動畫，用 CADisplayLink 記每一格的間隔，
///   結束後把統計一起寫進同一個檔案
///
/// 檔案每行一個 `key=value`。量到的是這台機器（多半是模擬器）的數字，不代表實機。
enum PerfProbe {
    static let fileName = "perf-probe.txt"
    private static let scriptSeconds: TimeInterval = 4.0

    /// AppDelegate 建立的時間（Unix 秒）。拿不到行程啟動時間時用它當起點
    private static var appDelegateTime: TimeInterval = 0
    private static var firstFrameHandled = false
    private static var recorder: FrameRecorder?

    static var isScriptRequested: Bool {
        UserDefaults.standard.bool(forKey: "perfProbe")
    }

    static func markAppDelegateCreated() {
        if appDelegateTime == 0 {
            appDelegateTime = Date().timeIntervalSince1970
        }
    }

    /// 第一個畫面出現、又過了一輪 runloop 之後呼叫。只有第一次有作用。
    static func firstFrameReached(host: PerfProbeHost?) {
        guard !firstFrameHandled else { return }
        firstFrameHandled = true
        guard DemoState.launchState != nil else { return }

        let now: TimeInterval = Date().timeIntervalSince1970
        var basis = "process_start"
        var launchMs: Double = -1
        if let start = processStartTime() {
            let value: Double = (now - start) * 1000.0
            if value >= 0, value < 600_000 {
                launchMs = value
            }
        }
        if launchMs < 0 {
            basis = "app_delegate"
            launchMs = appDelegateTime > 0 ? max(0, (now - appDelegateTime) * 1000.0) : 0
        }

        var lines: [String] = [
            "launch_to_first_frame_ms=\(Int(launchMs.rounded()))",
            "launch_basis=\(basis)",
            "device=\(deviceKind)",
        ]
        write(lines)

        guard isScriptRequested, let host = host else { return }
        let frames = FrameRecorder()
        recorder = frames
        frames.start()
        runScript(host: host)
        DispatchQueue.main.asyncAfter(deadline: .now() + scriptSeconds) {
            frames.stop()
            lines.append(contentsOf: frames.summaryLines())
            write(lines)
            recorder = nil
        }
    }

    private static var deviceKind: String {
        #if targetEnvironment(simulator)
        return "simulator"
        #else
        return "device"
        #endif
    }

    /// 這個行程的啟動時間（Unix 秒），問核心拿
    private static func processStartTime() -> TimeInterval? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var info = kinfo_proc()
        var size: Int = MemoryLayout<kinfo_proc>.stride
        let result: Int32 = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        guard result == 0, size > 0 else { return nil }
        let started: timeval = info.kp_proc.p_un.__p_starttime
        let seconds: TimeInterval = TimeInterval(started.tv_sec) + TimeInterval(started.tv_usec) / 1_000_000.0
        return seconds > 0 ? seconds : nil
    }

    /// 固定的動畫：按鍵列來回捲，中間穿插幾次點擊的波紋
    private static func runScript(host: PerfProbeHost) {
        let leg: TimeInterval = 0.8
        for index in 0..<5 {
            let delay: TimeInterval = TimeInterval(index) * leg
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak host] in
                host?.perfProbeScrollKeys(toEnd: index % 2 == 0, duration: leg - 0.1)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (delay + 0.4)) { [weak host] in
                host?.perfProbePulse()
            }
        }
    }

    private static func write(_ lines: [String]) {
        guard let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return
        }
        let url: URL = folder.appendingPathComponent(fileName)
        let text: String = lines.joined(separator: "\n") + "\n"
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// 用 CADisplayLink 記每一格跟上一格隔了多久
private final class FrameRecorder: NSObject {
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var intervalsMs: [Double] = []

    func start() {
        intervalsMs.reserveCapacity(600)
        let displayLink = CADisplayLink(target: self, selector: #selector(tick(_:)))
        displayLink.add(to: .main, forMode: .common)
        link = displayLink
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ sender: CADisplayLink) {
        let timestamp: CFTimeInterval = sender.timestamp
        if lastTimestamp > 0 {
            intervalsMs.append((timestamp - lastTimestamp) * 1000.0)
        }
        lastTimestamp = timestamp
    }

    func summaryLines() -> [String] {
        let count: Int = intervalsMs.count
        guard count > 0 else {
            return ["frames=0", "duration_ms=0", "avg_frame_ms=0", "p95_frame_ms=0", "max_frame_ms=0", "frames_over_25ms=0"]
        }
        let total: Double = intervalsMs.reduce(0, +)
        let sorted: [Double] = intervalsMs.sorted()
        let p95Index: Int = min(count - 1, Int((Double(count) * 0.95).rounded(.up)) - 1)
        let p95: Double = sorted[max(0, p95Index)]
        let longest: Double = sorted[count - 1]
        let slow: Int = intervalsMs.filter { $0 > 25.0 }.count
        return [
            "frames=\(count)",
            "duration_ms=\(Int(total.rounded()))",
            String(format: "avg_frame_ms=%.2f", total / Double(count)),
            String(format: "p95_frame_ms=%.2f", p95),
            String(format: "max_frame_ms=%.2f", longest),
            "frames_over_25ms=\(slow)",
        ]
    }
}
