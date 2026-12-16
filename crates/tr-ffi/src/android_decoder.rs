//! AMediaCodec 硬體解碼，直接輸出到 Surface。
//!
//! 要怎麼做的判斷都在 `decoder_logic`（有單元測試），這裡只照結論去呼叫 NDK。
//! 這個檔案還沒有在 Android 上建置或執行過；在桌面主機上只用 `host-typecheck` 做過型別檢查。

use crate::decoder_logic::{
    ConfigKey, DecodeStatus, DecoderGate, FrameDecision, INFO_OUTPUT_BUFFERS_CHANGED,
    INFO_OUTPUT_FORMAT_CHANGED, INFO_TRY_AGAIN_LATER, INPUT_DEQUEUE_TIMEOUT_US, InputPlan,
    MAX_OUTPUT_EVENTS_PER_CALL, OutputAction, classify_output, config_differs, configure_size,
    displayed_size, input_size_hint, plan_input, pts_90khz_to_us,
};
use ndk_sys::*;
use std::ffi::CStr;
use std::ptr;
use tr_proto::video::{ParsedAccessUnit, VideoCodecKind};

// `decoder_logic` 裡寫死的數字要和 NDK 的一樣，不一樣就不讓它編過
const _: () = {
    assert!(AMEDIACODEC_INFO_TRY_AGAIN_LATER as isize == INFO_TRY_AGAIN_LATER);
    assert!(AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED as isize == INFO_OUTPUT_FORMAT_CHANGED);
    assert!(AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED as isize == INFO_OUTPUT_BUFFERS_CHANGED);
};

/// 一次 `decode_access_unit` 的結果
pub struct DecodeOutcome {
    pub status: DecodeStatus,
    /// 這個工作階段第一次有畫面送到 Surface（呼叫端據此送出 video-ready）
    pub first_frame_rendered: bool,
    /// 解碼器回報了新的輸出格式：實際顯示的寬高
    pub output_size: Option<(u32, u32)>,
}

pub struct AndroidHardwareDecoder {
    codec: *mut AMediaCodec,
    window: *mut ANativeWindow,
    config: Option<ConfigKey>,
    gate: DecoderGate,
    /// 下一張關鍵幀一定要重設解碼器（輸入緩衝區太小之後）
    force_reconfigure: bool,
    max_input_size: Option<i32>,
    requested_viewport: Option<(u32, u32)>,
    first_output_emitted: bool,
    pub codec_name: String,
}

// 兩個指標只在持有外層 Mutex 時使用
unsafe impl Send for AndroidHardwareDecoder {}

impl Default for AndroidHardwareDecoder {
    fn default() -> Self {
        Self::new()
    }
}

impl AndroidHardwareDecoder {
    /// 一開始沒有 Surface 也沒有解碼器
    pub fn new() -> Self {
        Self {
            codec: ptr::null_mut(),
            window: ptr::null_mut(),
            config: None,
            gate: DecoderGate::new(),
            force_reconfigure: false,
            max_input_size: None,
            requested_viewport: None,
            first_output_emitted: false,
            codec_name: String::new(),
        }
    }

    /// App 在 offer 裡要求的畫面大小。只在 SPS 讀不出大小時拿來設定解碼器
    pub fn set_requested_viewport(&mut self, width: u32, height: u32) {
        self.requested_viewport = if width > 0 && height > 0 { Some((width, height)) } else { None };
    }

    /// 換 Surface（螢幕旋轉、摺疊機內外螢幕切換、App 進背景）。
    ///
    /// 傳空指標代表 Surface 沒了：解碼器一定要放掉，因為它還握著舊的 Surface；
    /// 下次接上之後要從關鍵幀重新開始。這個函式會接手 `new_window` 的那一個參考計數。
    ///
    /// 回傳值：接上了 Surface 而且解碼器正在等關鍵幀（呼叫端應該向主機要一張）。
    ///
    /// # Safety
    /// `new_window` 是空指標，或是 `ANativeWindow_fromSurface` 拿到、還沒被釋放的指標。
    pub unsafe fn update_surface(&mut self, new_window: *mut ANativeWindow) -> bool {
        let old_window = std::mem::replace(&mut self.window, new_window);
        if new_window.is_null() {
            self.release_codec();
            self.gate.require_keyframe();
        } else if !self.codec.is_null() {
            let st = unsafe { AMediaCodec_setOutputSurface(self.codec, new_window) };
            if st != media_status_t::AMEDIA_OK {
                // 換不過去就整個重來，下一張關鍵幀會重新設定
                self.release_codec();
                self.gate.require_keyframe();
            }
        }
        if !old_window.is_null() {
            unsafe { ANativeWindow_release(old_window) };
        }
        // 有 Surface 可以畫、但還在等關鍵幀：呼叫端該去要一張
        !new_window.is_null() && self.gate.awaiting_keyframe()
    }

    unsafe fn configure(&mut self, au: &ParsedAccessUnit<'_>, key: ConfigKey) -> Result<(), String> {
        self.release_codec();

        let mime = match key.codec {
            VideoCodecKind::Hevc => c"video/hevc",
            VideoCodecKind::H264 => c"video/avc",
        };
        let (width, height) = configure_size(au.dimensions(), self.requested_viewport);

        unsafe {
            let codec = AMediaCodec_createDecoderByType(mime.as_ptr());
            if codec.is_null() {
                return Err(format!("AMediaCodec_createDecoderByType failed for {:?}", key.codec));
            }

            let mut name_ptr: *mut std::os::raw::c_char = ptr::null_mut();
            if AMediaCodec_getName(codec, &mut name_ptr) == media_status_t::AMEDIA_OK && !name_ptr.is_null() {
                self.codec_name = CStr::from_ptr(name_ptr).to_string_lossy().into_owned();
                AMediaCodec_releaseName(codec, name_ptr);
            }

            let fmt = AMediaFormat_new();
            if fmt.is_null() {
                AMediaCodec_delete(codec);
                return Err("AMediaFormat_new failed".to_string());
            }
            AMediaFormat_setString(fmt, c"mime".as_ptr(), mime.as_ptr());
            AMediaFormat_setInt32(fmt, c"width".as_ptr(), width as i32);
            AMediaFormat_setInt32(fmt, c"height".as_ptr(), height as i32);
            // Android 11+ 硬體極低延遲旗標與即時排程優先級
            AMediaFormat_setInt32(fmt, c"low-latency".as_ptr(), 1);
            AMediaFormat_setInt32(fmt, c"priority".as_ptr(), 0);
            if let Some(size) = self.max_input_size {
                AMediaFormat_setInt32(fmt, c"max-input-size".as_ptr(), size);
            }

            // HEVC: VPS+SPS+PPS 串接進單一 csd-0；H.264: SPS 放 csd-0、PPS 放 csd-1
            AMediaFormat_setBuffer(fmt, c"csd-0".as_ptr(), key.csd0.as_ptr() as *const _, key.csd0.len());
            if let Some(csd1) = &key.csd1 {
                AMediaFormat_setBuffer(fmt, c"csd-1".as_ptr(), csd1.as_ptr() as *const _, csd1.len());
            }

            let st = AMediaCodec_configure(codec, fmt, self.window, ptr::null_mut(), 0);
            AMediaFormat_delete(fmt);
            if st != media_status_t::AMEDIA_OK {
                AMediaCodec_delete(codec);
                return Err(format!("AMediaCodec_configure failed: {:?}", st));
            }

            let st_start = AMediaCodec_start(codec);
            if st_start != media_status_t::AMEDIA_OK {
                AMediaCodec_delete(codec);
                return Err(format!("AMediaCodec_start failed: {:?}", st_start));
            }

            self.codec = codec;
        }
        self.config = Some(key);
        self.force_reconfigure = false;
        Ok(())
    }

    /// 把一張畫面交給解碼器，並把已經解好的畫面送到 Surface。
    ///
    /// # Safety
    /// 只能在持有這個解碼器的鎖時呼叫；Surface 在呼叫期間必須有效。
    pub unsafe fn decode_access_unit(
        &mut self,
        annexb: &[u8],
        au: &ParsedAccessUnit<'_>,
        pts_90khz: u64,
    ) -> DecodeOutcome {
        let mut outcome = DecodeOutcome {
            status: DecodeStatus::Queued,
            first_frame_rendered: false,
            output_size: None,
        };

        // 只有參數集齊全的關鍵幀能（重新）設定解碼器
        let next_key = if au.is_keyframe && au.has_complete_param_sets() {
            au.build_android_csd().map(|(csd0, csd1)| ConfigKey { codec: au.codec, csd0, csd1 })
        } else {
            None
        };
        let differs = next_key
            .as_ref()
            .is_some_and(|key| config_differs(self.config.as_ref(), key, self.force_reconfigure));

        match self
            .gate
            .decide(!self.window.is_null(), !self.codec.is_null(), next_key.is_some(), differs)
        {
            FrameDecision::Dead => {
                outcome.status = DecodeStatus::Dead;
                return outcome;
            }
            FrameDecision::NoSurface => {
                outcome.status = DecodeStatus::NoSurface;
                return outcome;
            }
            FrameDecision::Skip => {
                outcome.status = DecodeStatus::SkippedAwaitingKeyframe;
                return outcome;
            }
            FrameDecision::Configure => {
                if let Some(key) = next_key
                    && let Err(message) = unsafe { self.configure(au, key) }
                {
                    return self.fail(au.codec, message, outcome);
                }
            }
            FrameDecision::Feed => {}
        }
        if self.codec.is_null() {
            // 閘門保證走不到這裡；真的走到也不能拿空指標去呼叫 NDK
            self.gate.require_keyframe();
            outcome.status = DecodeStatus::DroppedNeedKeyframe("decoder not configured");
            return outcome;
        }

        // 先把解好的畫面送走騰出空間，再餵新的，再送一次
        if let Err(message) = unsafe { self.drain_output(&mut outcome) } {
            return self.fail(au.codec, message, outcome);
        }
        match unsafe { self.feed_input(annexb, pts_90khz) } {
            Ok(None) => {}
            Ok(Some(reason)) => {
                self.gate.require_keyframe();
                outcome.status = DecodeStatus::DroppedNeedKeyframe(reason);
            }
            Err(message) => return self.fail(au.codec, message, outcome),
        }
        if let Err(message) = unsafe { self.drain_output(&mut outcome) } {
            return self.fail(au.codec, message, outcome);
        }
        outcome
    }

    /// `Ok(Some(原因))` 代表這張畫面沒進解碼器，要等下一張關鍵幀
    unsafe fn feed_input(&mut self, annexb: &[u8], pts_90khz: u64) -> Result<Option<&'static str>, String> {
        if annexb.is_empty() {
            return Ok(None);
        }
        let pts_us = pts_90khz_to_us(pts_90khz);
        unsafe {
            let index = AMediaCodec_dequeueInputBuffer(self.codec, INPUT_DEQUEUE_TIMEOUT_US);
            let mut capacity: usize = 0;
            let buffer = if index >= 0 {
                AMediaCodec_getInputBuffer(self.codec, index as usize, &mut capacity)
            } else {
                ptr::null_mut()
            };
            let usable = if buffer.is_null() { None } else { Some(capacity) };

            match plan_input(index, usable, annexb.len()) {
                InputPlan::Fill(idx) => {
                    ptr::copy_nonoverlapping(annexb.as_ptr(), buffer, annexb.len());
                    let st = AMediaCodec_queueInputBuffer(self.codec, idx, 0, annexb.len(), pts_us, 0);
                    if st != media_status_t::AMEDIA_OK {
                        return Err(format!("queueInputBuffer error: {:?}", st));
                    }
                    Ok(None)
                }
                InputPlan::DropNoBuffer => Ok(Some("no input buffer in time")),
                InputPlan::ReturnEmptyAndDrop(idx) => {
                    // 拿到的緩衝區一定要還回去（排一個長度 0 的進去），不然解碼器會少一個可用的
                    self.max_input_size = Some(input_size_hint(annexb.len()));
                    self.force_reconfigure = true;
                    let st = AMediaCodec_queueInputBuffer(self.codec, idx, 0, 0, pts_us, 0);
                    if st != media_status_t::AMEDIA_OK {
                        return Err(format!("queueInputBuffer (empty) error: {:?}", st));
                    }
                    Ok(Some("input buffer too small"))
                }
                InputPlan::Fatal(code) => Err(format!("dequeueInputBuffer error: {code}")),
            }
        }
    }

    unsafe fn drain_output(&mut self, outcome: &mut DecodeOutcome) -> Result<(), String> {
        unsafe {
            let mut info: AMediaCodecBufferInfo = std::mem::zeroed();
            for _ in 0..MAX_OUTPUT_EVENTS_PER_CALL {
                let index = AMediaCodec_dequeueOutputBuffer(self.codec, &mut info, 0);
                match classify_output(index) {
                    OutputAction::Render(idx) => {
                        // render = true 直接零 CPU 拷貝送往 SurfaceView (HWC)
                        let st = AMediaCodec_releaseOutputBuffer(self.codec, idx, true);
                        if st == media_status_t::AMEDIA_OK && !self.first_output_emitted {
                            self.first_output_emitted = true;
                            outcome.first_frame_rendered = true;
                        }
                    }
                    OutputAction::FormatChanged => {
                        if let Some(size) = self.read_output_size() {
                            outcome.output_size = Some(size);
                        }
                    }
                    OutputAction::BuffersChanged => {}
                    OutputAction::Done => break,
                    OutputAction::Fatal(code) => {
                        return Err(format!("dequeueOutputBuffer error: {code}"));
                    }
                }
            }
        }
        Ok(())
    }

    /// 從解碼器目前的輸出格式讀出實際顯示的寬高
    unsafe fn read_output_size(&mut self) -> Option<(u32, u32)> {
        unsafe {
            let fmt = AMediaCodec_getOutputFormat(self.codec);
            if fmt.is_null() {
                return None;
            }
            let get = |name: &CStr| {
                let mut value: i32 = 0;
                AMediaFormat_getInt32(fmt, name.as_ptr(), &mut value).then_some(value)
            };
            let width = get(c"width");
            let height = get(c"height");
            // 顯示範圍在 NDK 是 "crop" 這個矩形；有些實作用四個整數鍵，兩種都試
            let (mut left, mut top, mut right, mut bottom) = (0i32, 0i32, 0i32, 0i32);
            let crop = if AMediaFormat_getRect(fmt, c"crop".as_ptr(), &mut left, &mut top, &mut right, &mut bottom) {
                Some((left, top, right, bottom))
            } else {
                match (get(c"crop-left"), get(c"crop-top"), get(c"crop-right"), get(c"crop-bottom")) {
                    (Some(l), Some(t), Some(r), Some(b)) => Some((l, t, r, b)),
                    _ => None,
                }
            };
            AMediaFormat_delete(fmt);
            displayed_size(width?, height?, crop)
        }
    }

    /// 解碼器不能用了：放掉它，之後的畫面都直接丟掉
    fn fail(&mut self, codec: VideoCodecKind, message: String, mut outcome: DecodeOutcome) -> DecodeOutcome {
        self.release_codec();
        self.gate.mark_dead();
        outcome.status = DecodeStatus::Fatal { codec, message };
        outcome
    }

    fn release_codec(&mut self) {
        if !self.codec.is_null() {
            unsafe {
                let _ = AMediaCodec_stop(self.codec);
                let _ = AMediaCodec_delete(self.codec);
            }
            self.codec = ptr::null_mut();
        }
        self.config = None;
    }
}

impl Drop for AndroidHardwareDecoder {
    fn drop(&mut self) {
        self.release_codec();
        if !self.window.is_null() {
            unsafe { ANativeWindow_release(self.window) };
            self.window = ptr::null_mut();
        }
    }
}
