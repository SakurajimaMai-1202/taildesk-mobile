//! Android JNI 橋接入口 (綁定 SurfaceView -> ANativeWindow -> AMediaCodec)

use crate::*;
use crate::android_decoder::{AndroidDecodeStatus, AndroidHardwareDecoder};
use jni::JNIEnv;
use jni::objects::{JClass, JObject, JString};
use jni::sys::{jboolean, jfloat, jint, jlong, jstring};
use std::sync::{Arc, Mutex};
use tr_rtc::engine::EngineCommander;

struct AndroidCallbacks {
    decoder: Arc<Mutex<Option<AndroidHardwareDecoder>>>,
    /// IO 執行緒開始時拿到的命令入口。不存 handle 的位址：handle 被 destroy 之後位址就不能用了
    commander: Option<EngineCommander>,
}

impl SessionCallbacks for AndroidCallbacks {
    fn on_started(&mut self, commander: EngineCommander) {
        self.commander = Some(commander);
    }

    fn on_video_frame(&mut self, annexb: &[u8], au: &ParsedAccessUnit<'_>, pts_90khz: u64) {
        if let Ok(mut guard) = self.decoder.lock() {
            if let Some(dec) = guard.as_mut() {
                let st = unsafe { dec.decode_access_unit(annexb, au, pts_90khz) };
                if matches!(st, AndroidDecodeStatus::FirstFrameRenderedToSurface) {
                    if let Some(commander) = &self.commander {
                        commander.send(EngineCommand::NotifyFirstFrameDecoded);
                    }
                }
            }
        }
    }
    fn on_host_message(&mut self, _msg: InboundHostMessage) {}
    fn on_connection_state(&mut self, _connected: bool) {}
    fn on_error(&mut self, _reason: String) {}
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_taildesk_mobile_NativeBridge_probeInterfacesJson<'a>(
    env: JNIEnv<'a>,
    _cls: JClass<'a>,
) -> jstring {
    let json = serde_json::to_string(&enumerate_local_interfaces()).unwrap_or_default();
    env.new_string(json).map(|s| s.into_raw()).unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_com_taildesk_mobile_NativeBridge_prepareSession<'a>(
    mut env: JNIEnv<'a>,
    _cls: JClass<'a>,
    require_ts: jboolean,
    explicit_bind: jboolean,
    hint_ip: JString<'a>,
    hevc_level: jint,
) -> jobjectArray_or_handle::JLongWithSdp<'a> {
    let hint_str: Option<String> = env.get_string(&hint_ip).ok().map(Into::into);
    let c_hint = hint_str.and_then(|s| CString::new(s).ok());
    let mut sdp_ptr: *mut c_char = ptr::null_mut();
    let handle = unsafe {
        tr_session_prepare(
            require_ts != 0,
            explicit_bind != 0,
            c_hint.as_ref().map_or(ptr::null(), |c| c.as_ptr()),
            hevc_level as u8,
            &mut sdp_ptr,
        )
    };
    let sdp_str = if !sdp_ptr.is_null() {
        let s = unsafe { CStr::from_ptr(sdp_ptr) }.to_string_lossy().into_owned();
        unsafe { tr_free_string(sdp_ptr) };
        s
    } else {
        String::new()
    };
    let out_str = format!("{}|{}", handle as usize as u64, sdp_str);
    env.new_string(out_str).map(|s| s.into_raw()).unwrap_or(ptr::null_mut())
}

mod jobjectArray_or_handle {
    pub type JLongWithSdp<'a> = jni::sys::jstring;
}

#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_com_taildesk_mobile_NativeBridge_attachSurface<'a>(
    env: JNIEnv<'a>,
    _cls: JClass<'a>,
    handle: jlong,
    surface: JObject<'a>,
) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if handle == 0 {
            return;
        }
        let h = unsafe { &*(handle as *const TrSessionHandle) };
        let win = if !surface.is_null() {
            unsafe { ndk_sys::ANativeWindow_fromSurface(env.get_native_interface(), surface.as_raw()) }
        } else {
            ptr::null_mut()
        };
        if let Ok(mut g) = h.android_surface.lock() {
            match g.as_mut() {
                Some(dec) => unsafe { dec.update_surface(win) },
                None if !win.is_null() => *g = Some(AndroidHardwareDecoder::new(win)),
                _ => {}
            }
        }
    }));
}

#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_com_taildesk_mobile_NativeBridge_startAndroidSession<'a>(
    mut env: JNIEnv<'a>,
    _cls: JClass<'a>,
    handle: jlong,
    answer_sdp: JString<'a>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        if handle == 0 {
            return start_status::NULL_ARGUMENT;
        }
        let h = unsafe { &*(handle as *const TrSessionHandle) };
        let Ok(ans): Result<String, _> = env.get_string(&answer_sdp).map(Into::into) else {
            return start_status::BAD_UTF8;
        };
        let cb = AndroidCallbacks {
            decoder: Arc::clone(&h.android_surface),
            commander: None,
        };
        h.start(&ans, cb)
    }))
    .unwrap_or(start_status::PANIC)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_taildesk_mobile_NativeBridge_pointerMove(
    _env: JNIEnv<'_>,
    _cls: JClass<'_>,
    handle: jlong,
    x: jfloat,
    y: jfloat,
) {
    tr_session_pointer_move(handle as *mut TrSessionHandle, x, y);
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_taildesk_mobile_NativeBridge_mouseButton(
    _env: JNIEnv<'_>,
    _cls: JClass<'_>,
    handle: jlong,
    down: jboolean,
    btn: jint,
    x: jfloat,
    y: jfloat,
) {
    tr_session_mouse_button(handle as *mut TrSessionHandle, down != 0, btn as u8, x, y);
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_taildesk_mobile_NativeBridge_wheel(
    _env: JNIEnv<'_>,
    _cls: JClass<'_>,
    handle: jlong,
    dx: jfloat,
    dy: jfloat,
) {
    tr_session_wheel(handle as *mut TrSessionHandle, dx, dy, true);
}

#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_com_taildesk_mobile_NativeBridge_sendKey<'a>(
    mut env: JNIEnv<'a>,
    _cls: JClass<'a>,
    handle: jlong,
    down: jboolean,
    repeat: jboolean,
    code: JString<'a>,
) {
    if let Ok(s) = env.get_string(&code) {
        let rs: String = s.into();
        if let Ok(cs) = CString::new(rs) {
            unsafe {
                tr_session_key(handle as *mut TrSessionHandle, down != 0, repeat != 0, cs.as_ptr());
            }
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_com_taildesk_mobile_NativeBridge_sendText<'a>(
    mut env: JNIEnv<'a>,
    _cls: JClass<'a>,
    handle: jlong,
    text: JString<'a>,
) {
    if let Ok(s) = env.get_string(&text) {
        let rs: String = s.into();
        if let Ok(cs) = CString::new(rs) {
            unsafe { tr_session_text_input(handle as *mut TrSessionHandle, cs.as_ptr()) };
        }
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_taildesk_mobile_NativeBridge_sendSas(
    _env: JNIEnv<'_>,
    _cls: JClass<'_>,
    handle: jlong,
) {
    tr_session_send_sas(handle as *mut TrSessionHandle);
}

#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_com_taildesk_mobile_NativeBridge_destroySession(
    _env: JNIEnv<'_>,
    _cls: JClass<'_>,
    handle: jlong,
) {
    unsafe { tr_session_destroy(handle as *mut TrSessionHandle) };
}
