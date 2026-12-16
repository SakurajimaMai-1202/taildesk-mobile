import AVFoundation
import CoreMedia
import QuartzCore
import VideoToolbox

/// 把核心送來的 H.264 / HEVC 幀解出來，放到 `displayLayer` 上。
///
/// 執行緒：
/// - `feedFrame` 由核心的 IO 執行緒呼叫，只做複製和排隊，不解碼、不等待。
/// - 解碼在自己的序列佇列上。
/// - 其他方法和所有回呼都在主執行緒。
///
/// 每個工作階段有一個 stream 編號（`beginStream`）。重連之後舊工作階段晚到的幀和回呼
/// 會因為編號不同而被丟掉。
final class VideoDecoderPipeline {
    let displayLayer = AVSampleBufferDisplayLayer()

    /// 這個 stream 第一次解出畫面
    var onFirstFrameDecoded: ((UInt64) -> Void)?
    /// 建不出解碼器，或一張幀解不出來。第二個參數是那一張是不是 HEVC。
    /// 發生之後到下一張關鍵幀之前的幀都會被丟掉
    var onHardwareDecodeFailure: ((UInt64, Bool) -> Void)?
    /// 丟過幀（排隊太多、解碼器被系統收走），需要主機再送一張關鍵幀。最多一秒一次
    var onNeedsKeyframe: ((UInt64) -> Void)?
    /// 畫面大小（像素）第一次知道，或在關鍵幀改變了
    var onPictureSizeChanged: ((UInt64, CGSize) -> Void)?
    /// 第一張畫面真的顯示出來，參數是從 `beginStream` 算起的秒數。只有 iOS 17.4 以上會回報
    var onFirstFrameDisplayedOnScreen: ((TimeInterval) -> Void)?

    /// 目前畫面的大小（像素），從 format description 讀出來的。還沒解過關鍵幀時是 nil
    private(set) var pictureSize: CGSize?

    // MARK: 內部型別

    private struct ParameterSets: Equatable {
        let isHevc: Bool
        let vps: [UInt8]
        let sps: [UInt8]
        let pps: [UInt8]
    }

    private struct PendingFrame {
        let stream: UInt64
        let isHevc: Bool
        let isKeyframe: Bool
        let parameterSets: ParameterSets?
        let payload: Data
        let pts90kHz: UInt64
    }

    /// 解碼回呼把結果放在這裡
    private final class DecodeOutcome {
        var called = false
        var status: OSStatus = noErr
        var image: CVImageBuffer?
        var pts = CMTime.invalid
    }

    // MARK: 進件管制（lock 保護；IO 執行緒、解碼佇列、主執行緒都會碰）

    private let lock = NSLock()
    private var acceptingStream: UInt64?
    private var pendingFrames = 0
    private var dropUntilKeyframe = true
    private var lastKeyframeAskNanos: UInt64 = 0

    /// 排隊中還沒解的幀最多幾張。60 fps 下大約半秒；超過就丟到下一張關鍵幀。
    /// 自己取的值，沒有在裝置上量過
    private static let maxPendingFrames = 30
    private static let keyframeAskIntervalNanos: UInt64 = 1_000_000_000

    // MARK: 解碼狀態（只在 decodeQueue 上碰）

    private let decodeQueue = DispatchQueue(label: "taildesk.video.decode", qos: .userInteractive)
    private var decoderStream: UInt64?
    private var currentParameterSets: ParameterSets?
    private var formatDesc: CMVideoFormatDescription?
    private var decompressionSession: VTDecompressionSession?
    private var framesDecodedCount: UInt64 = 0

    // MARK: 主執行緒

    private var connectStartTime = CACurrentMediaTime()
    private var firstDisplayReported = false
    private var readyObserver: NSKeyValueObservation?

    init() {
        displayLayer.videoGravity = .resizeAspect
        if #available(iOS 17.4, *) {
            readyObserver = displayLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
                guard layer.isReadyForDisplay else { return }
                DispatchQueue.main.async {
                    guard let self = self, !self.firstDisplayReported else { return }
                    self.firstDisplayReported = true
                    self.onFirstFrameDisplayedOnScreen?(CACurrentMediaTime() - self.connectStartTime)
                }
            }
        }
    }

    deinit {
        readyObserver?.invalidate()
        if let session = decompressionSession {
            VTDecompressionSessionInvalidate(session)
        }
    }

    // MARK: 工作階段的開始和結束（主執行緒）

    /// 新的工作階段要開始送幀了。在 `tr_session_start_ios` 之前呼叫。
    /// 上一個工作階段的最後一張畫面留在畫面上，直到新的關鍵幀解出來。
    func beginStream(_ stream: UInt64) {
        lock.lock()
        acceptingStream = stream
        dropUntilKeyframe = true
        lastKeyframeAskNanos = 0
        lock.unlock()
        connectStartTime = CACurrentMediaTime()
        firstDisplayReported = false
    }

    /// 這個工作階段結束了，之後它的幀一律不收
    func endStream(_ stream: UInt64) {
        lock.lock()
        if acceptingStream == stream {
            acceptingStream = nil
        }
        lock.unlock()
    }

    /// App 從背景回來：背景期間系統可能已經把硬體解碼器收走。
    /// 丟掉解碼器，等下一張關鍵幀重建。跟主機要關鍵幀是呼叫端的事。
    func invalidateDecoder() {
        lock.lock()
        dropUntilKeyframe = true
        lock.unlock()
        decodeQueue.async { [weak self] in
            self?.resetDecoder()
        }
    }

    /// 全部收掉，畫面清空
    func teardown() {
        lock.lock()
        acceptingStream = nil
        dropUntilKeyframe = true
        lock.unlock()
        pictureSize = nil
        decodeQueue.async { [weak self] in
            guard let self = self else { return }
            self.resetDecoder()
            self.decoderStream = nil
            self.displayLayer.flushAndRemoveImage()
        }
    }

    // MARK: 進件（核心的 IO 執行緒）

    /// 核心拆好的一張幀。參數集是不含起始碼的 NAL 內容，非關鍵幀時是空的；
    /// `payload` 是 4-byte 大端長度前綴的 NAL。指標只在這次呼叫期間有效，所以在這裡就複製。
    func feedFrame(
        stream: UInt64,
        isHevc: Bool,
        isKeyframe: Bool,
        vps: UnsafeBufferPointer<UInt8>,
        sps: UnsafeBufferPointer<UInt8>,
        pps: UnsafeBufferPointer<UInt8>,
        payload: UnsafeBufferPointer<UInt8>,
        pts90kHz: UInt64
    ) {
        guard !payload.isEmpty else { return }

        var needsKeyframe = false
        lock.lock()
        var admitted = (acceptingStream == stream)
        if admitted {
            if isKeyframe {
                // 關鍵幀可以重新起頭：就算排隊滿了也收，前面排的會很快被消化掉
                dropUntilKeyframe = false
            } else if dropUntilKeyframe {
                admitted = false
            } else if pendingFrames >= VideoDecoderPipeline.maxPendingFrames {
                // 丟了一張之後，後面的非關鍵幀都接不上
                dropUntilKeyframe = true
                admitted = false
            }
            if !admitted {
                let now = DispatchTime.now().uptimeNanoseconds
                if now &- lastKeyframeAskNanos >= VideoDecoderPipeline.keyframeAskIntervalNanos {
                    lastKeyframeAskNanos = now
                    needsKeyframe = true
                }
            }
        }
        if admitted {
            pendingFrames += 1
        }
        lock.unlock()

        if needsKeyframe {
            DispatchQueue.main.async { [weak self] in
                self?.onNeedsKeyframe?(stream)
            }
        }
        guard admitted else { return }

        var parameterSets: ParameterSets?
        if isKeyframe, !sps.isEmpty, !pps.isEmpty, !isHevc || !vps.isEmpty {
            parameterSets = ParameterSets(
                isHevc: isHevc,
                vps: isHevc ? Array(vps) : [],
                sps: Array(sps),
                pps: Array(pps)
            )
        }
        let frame = PendingFrame(
            stream: stream,
            isHevc: isHevc,
            isKeyframe: isKeyframe,
            parameterSets: parameterSets,
            payload: Data(buffer: payload),
            pts90kHz: pts90kHz
        )
        decodeQueue.async { [weak self] in
            self?.decode(frame)
        }
    }

    // MARK: 解碼（decodeQueue）

    private func decode(_ frame: PendingFrame) {
        lock.lock()
        pendingFrames -= 1
        let live = (acceptingStream == frame.stream)
        lock.unlock()
        guard live else { return }

        if decoderStream != frame.stream {
            // 新的工作階段：解碼器從頭來，第一張畫面也重新算
            resetDecoder()
            decoderStream = frame.stream
            framesDecodedCount = 0
        }

        // 關鍵幀帶的參數集或編碼格式跟手上的不一樣，就重建 format description 和解碼器
        if let sets = frame.parameterSets, sets != currentParameterSets || decompressionSession == nil {
            guard configure(sets, stream: frame.stream) else {
                failed(frame)
                return
            }
        }

        guard let format = formatDesc,
              let session = decompressionSession,
              currentParameterSets?.isHevc == frame.isHevc else {
            // 還沒有對得上的解碼器（沒看過關鍵幀，或編碼格式中途換了）
            skipUntilKeyframe(stream: frame.stream)
            return
        }

        guard let sample = makeSampleBuffer(frame, format: format) else {
            failed(frame)
            return
        }

        let outcome = DecodeOutcome()
        var infoFlags = VTDecodeInfoFlags()
        let submitStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sample,
            flags: [._1xRealTimePlayback],
            infoFlagsOut: &infoFlags
        ) { status, _, imageBuffer, pts, _ in
            outcome.called = true
            outcome.status = status
            outcome.image = imageBuffer
            outcome.pts = pts
        }
        // 沒有要求非同步解碼，回呼應該已經跑完；再等一次確保 outcome 不會被兩邊同時碰
        VTDecompressionSessionWaitForAsynchronousFrames(session)

        let status = (submitStatus != noErr) ? submitStatus : outcome.status
        if status == kVTInvalidSessionErr {
            // 解碼器被系統收走（多半是進過背景）。不算解碼失敗，等下一張關鍵幀重建
            resetDecoder()
            skipUntilKeyframe(stream: frame.stream)
            return
        }
        guard status == noErr else {
            failed(frame)
            return
        }
        guard outcome.called, let image = outcome.image else {
            // 解碼器自己決定不輸出這一張，不是錯誤
            return
        }

        framesDecodedCount += 1
        if framesDecodedCount == 1 {
            let stream = frame.stream
            DispatchQueue.main.async { [weak self] in
                self?.onFirstFrameDecoded?(stream)
            }
        }
        enqueueDecodedPixelBuffer(image, pts: outcome.pts)
    }

    /// 這一張解不出來：解碼器丟掉，之後的幀丟到下一張關鍵幀，然後告訴上層
    private func failed(_ frame: PendingFrame) {
        resetDecoder()
        lock.lock()
        dropUntilKeyframe = true
        lock.unlock()
        let stream = frame.stream
        let isHevc = frame.isHevc
        DispatchQueue.main.async { [weak self] in
            self?.onHardwareDecodeFailure?(stream, isHevc)
        }
    }

    private func skipUntilKeyframe(stream: UInt64) {
        var ask = false
        lock.lock()
        dropUntilKeyframe = true
        let now = DispatchTime.now().uptimeNanoseconds
        if now &- lastKeyframeAskNanos >= VideoDecoderPipeline.keyframeAskIntervalNanos {
            lastKeyframeAskNanos = now
            ask = true
        }
        lock.unlock()
        if ask {
            DispatchQueue.main.async { [weak self] in
                self?.onNeedsKeyframe?(stream)
            }
        }
    }

    private func resetDecoder() {
        if let session = decompressionSession {
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
        }
        decompressionSession = nil
        formatDesc = nil
        currentParameterSets = nil
    }

    /// 用新的參數集建 format description；現有的解碼器吃得下就留著，吃不下就重建
    private func configure(_ sets: ParameterSets, stream: UInt64) -> Bool {
        guard let desc = VideoDecoderPipeline.makeFormatDescription(sets) else {
            return false
        }
        if let session = decompressionSession,
           VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: desc) {
            formatDesc = desc
            currentParameterSets = sets
        } else {
            resetDecoder()
            guard let session = VideoDecoderPipeline.makeSession(desc) else {
                return false
            }
            decompressionSession = session
            formatDesc = desc
            currentParameterSets = sets
        }

        let size = VideoDecoderPipeline.pictureSize(of: desc)
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let live = (self.acceptingStream == stream)
            self.lock.unlock()
            guard live, self.pictureSize != size else { return }
            self.pictureSize = size
            self.onPictureSizeChanged?(stream, size)
        }
        return true
    }

    /// 顯示用的畫面大小：套用 clean aperture 和像素長寬比；讀不到就用編碼的寬高
    private static func pictureSize(of desc: CMVideoFormatDescription) -> CGSize {
        let presentation = CMVideoFormatDescriptionGetPresentationDimensions(
            desc,
            usePixelAspectRatio: true,
            useCleanAperture: true
        )
        if presentation.width >= 1, presentation.height >= 1 {
            return presentation
        }
        let coded = CMVideoFormatDescriptionGetDimensions(desc)
        return CGSize(width: CGFloat(coded.width), height: CGFloat(coded.height))
    }

    private static func makeFormatDescription(_ sets: ParameterSets) -> CMVideoFormatDescription? {
        let parts: [[UInt8]] = sets.isHevc ? [sets.vps, sets.sps, sets.pps] : [sets.sps, sets.pps]
        // 幾段接成一塊連續的記憶體，這樣所有指標在同一個範圍內都有效
        var joined = [UInt8]()
        var offsets = [Int]()
        var sizes = [Int]()
        for part in parts {
            guard !part.isEmpty else { return nil }
            offsets.append(joined.count)
            sizes.append(part.count)
            joined.append(contentsOf: part)
        }

        var desc: CMFormatDescription?
        let status: OSStatus = joined.withUnsafeBufferPointer { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return kCMFormatDescriptionError_InvalidParameter }
            let pointers: [UnsafePointer<UInt8>] = offsets.map { base + $0 }
            return pointers.withUnsafeBufferPointer { pointerBuf -> OSStatus in
                sizes.withUnsafeBufferPointer { sizeBuf -> OSStatus in
                    guard let pointerBase = pointerBuf.baseAddress, let sizeBase = sizeBuf.baseAddress else {
                        return kCMFormatDescriptionError_InvalidParameter
                    }
                    if sets.isHevc {
                        return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: parts.count,
                            parameterSetPointers: pointerBase,
                            parameterSetSizes: sizeBase,
                            nalUnitHeaderLength: 4,
                            extensions: nil,
                            formatDescriptionOut: &desc
                        )
                    }
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: parts.count,
                        parameterSetPointers: pointerBase,
                        parameterSetSizes: sizeBase,
                        nalUnitHeaderLength: 4,
                        formatDescriptionOut: &desc
                    )
                }
            }
        }
        guard status == noErr else { return nil }
        return desc
    }

    private static func makeSession(_ desc: CMVideoFormatDescription) -> VTDecompressionSession? {
        var decoderSpec: [String: Any] = [:]
        if #available(iOS 17.0, *) {
            // iOS 17 之前沒有這個鍵，系統本來就會優先用硬體解碼
            decoderSpec[kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder as String] = true
        }
        let attrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ]
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: desc,
            decoderSpecification: decoderSpec.isEmpty ? nil : decoderSpec as CFDictionary,
            imageBufferAttributes: attrs as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &session
        )
        guard status == noErr, let created = session else { return nil }
        VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        return created
    }

    private func makeSampleBuffer(_ frame: PendingFrame, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        let length = frame.payload.count
        var blockBuf: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: length,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: length,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuf
        ) == kCMBlockBufferNoErr, let block = blockBuf else { return nil }

        let copyStatus: OSStatus = frame.payload.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: length
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }

        var sampleBuf: CMSampleBuffer?
        var sampleSize = length
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(frame.pts90kHz & 0x7FFF_FFFF_FFFF_FFFF), timescale: 90_000),
            decodeTimeStamp: .invalid
        )
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuf
        ) == noErr else { return nil }
        return sampleBuf
    }

    private func enqueueDecodedPixelBuffer(_ pixelBuffer: CVImageBuffer, pts: CMTime) {
        var videoFormat: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &videoFormat
        ) == noErr, let fmt = videoFormat else { return }

        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var outSample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: fmt,
            sampleTiming: &timing,
            sampleBufferOut: &outSample
        ) == noErr, let sb = outSample else { return }

        // 遠端桌面要的是最新的畫面，不照時間戳排程
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        if displayLayer.status == .failed || displayLayer.requiresFlushToResumeDecoding {
            displayLayer.flush()
        }
        displayLayer.enqueue(sb)
    }
}
