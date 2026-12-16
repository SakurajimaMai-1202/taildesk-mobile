#[cfg(any(target_os = "android", feature = "host-typecheck"))]
pub mod android_decoder;

use std::ffi::{CStr, CString, c_char, c_void};
use std::net::IpAddr;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr;
use tr_proto::control::InboundHostMessage;
use tr_proto::video::{ParsedAccessUnit, VideoCodecKind};
use tr_proto::wire::MouseButton;
use tr_rtc::engine::{EngineCommand, PreparedRtcSession, RunningRtcHandle, SessionCallbacks};
use tr_rtc::net_probe::{UdpBindPolicy, bind_session_udp, enumerate_local_interfaces};

pub struct TrSessionHandle {
    prepared: Option<PreparedRtcSession>,
    running: Option<RunningRtcHandle>,
    #[cfg(any(target_os = "android", feature = "host-typecheck"))]
    android_surface: std::sync::Arc<std::sync::Mutex<Option<android_decoder::AndroidHardwareDecoder>>>,
}

pub type TrIosVideoCallback = extern "C" fn(
    user_data: *mut c_void,
    is_hevc: bool,
    is_keyframe: bool,
    vps_ptr: *const u8,
    vps_len: usize,
    sps_ptr: *const u8,
    sps_len: usize,
    pps_ptr: *const u8,
    pps_len: usize,
    hvcc_ptr: *const u8,
    hvcc_len: usize,
    pts_90khz: u64,
);

pub type TrEventCallback =
    extern "C" fn(user_data: *mut c_void, event_kind: i32, detail_utf8: *const c_char);

struct SendPtr(*mut c_void);
unsafe impl Send for SendPtr {}

struct IosCallbackBridge {
    user_data: SendPtr,
    on_video: TrIosVideoCallback,
    on_event: TrEventCallback,
}

impl IosCallbackBridge {
    fn emit_event(&self, kind: i32, text: &str) {
        if let Ok(cstr) = CString::new(text) {
            (self.on_event)(self.user_data.0, kind, cstr.as_ptr());
        }
    }
}

impl SessionCallbacks for IosCallbackBridge {
    fn on_video_frame(&mut self, _annexb: &[u8], au: &ParsedAccessUnit<'_>, pts_90khz: u64) {
        let hvcc = au.to_length_prefixed_hvcc_avcc();
        if hvcc.is_empty() {
            return;
        }
        let (vps_p, vps_l) = au.vps.map(|s| (s.as_ptr(), s.len())).unwrap_or((ptr::null(), 0));
        let (sps_p, sps_l) = au.sps.map(|s| (s.as_ptr(), s.len())).unwrap_or((ptr::null(), 0));
        let (pps_p, pps_l) = au.pps.map(|s| (s.as_ptr(), s.len())).unwrap_or((ptr::null(), 0));

        (self.on_video)(
            self.user_data.0,
            au.codec == VideoCodecKind::Hevc,
            au.is_keyframe,
            vps_p,
            vps_l,
            sps_p,
            sps_l,
            pps_p,
            pps_l,
            hvcc.as_ptr(),
            hvcc.len(),
            pts_90khz,
        );
    }

    fn on_host_message(&mut self, msg: InboundHostMessage) {
        match msg {
            InboundHostMessage::CursorShape { cursor, .. } => self.emit_event(3, &cursor),
            InboundHostMessage::DisplayConfigurationChanged => self.emit_event(4, "display-changed"),
            InboundHostMessage::SasResult { ok: true, .. } => self.emit_event(5, "sas-ok"),
            InboundHostMessage::SasResult { ok: false, .. } => self.emit_event(6, "sas-failed"),
            _ => {}
        }
    }

    fn on_connection_state(&mut self, connected: bool) {
        self.emit_event(if connected { 1 } else { 2 }, "");
    }

    fn on_error(&mut self, reason: String) {
        self.emit_event(-1, &reason);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tr_probe_interfaces_json() -> *mut c_char {
    catch_unwind(|| {
        let list = enumerate_local_interfaces();
        let json = serde_json::to_string(&list).unwrap_or_else(|_| "[]".to_string());
        CString::new(json).map(CString::into_raw).unwrap_or(ptr::null_mut())
    })
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn tr_free_string(ptr: *mut c_char) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if !ptr.is_null() {
            unsafe { drop(CString::from_raw(ptr)) };
        }
    }));
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn tr_session_prepare(
    require_tailscale: bool,
    explicit_bind: bool,
    hint_ip_utf8: *const c_char,
    hevc_level_id: u8,
    out_offer_sdp: *mut *mut c_char,
) -> *mut TrSessionHandle {
    catch_unwind(AssertUnwindSafe(|| {
        let mut hints = Vec::new();
        if !hint_ip_utf8.is_null() {
            if let Ok(s) = unsafe { CStr::from_ptr(hint_ip_utf8) }.to_str() {
                if let Ok(ip) = s.parse::<IpAddr>() {
                    hints.push(ip);
                }
            }
        }
        let policy = if explicit_bind {
            UdpBindPolicy::ExplicitInterfaceIp
        } else {
            UdpBindPolicy::WildcardOsRoute
        };
        let Ok((sock, cands)) = bind_session_udp(require_tailscale, policy, &hints) else {
            return ptr::null_mut();
        };
        let lvl = if hevc_level_id > 0 { Some(hevc_level_id) } else { None };
        let Ok(prepared) = PreparedRtcSession::create(sock, &cands, lvl, false) else {
            return ptr::null_mut();
        };
        if !out_offer_sdp.is_null() {
            if let Ok(cs) = CString::new(prepared.offer_sdp.clone()) {
                unsafe { *out_offer_sdp = cs.into_raw() };
            }
        }
        Box::into_raw(Box::new(TrSessionHandle {
            prepared: Some(prepared),
            running: None,
            #[cfg(any(target_os = "android", feature = "host-typecheck"))]
            android_surface: std::sync::Arc::new(std::sync::Mutex::new(None)),
        }))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn tr_session_start_ios(
    handle: *mut TrSessionHandle,
    answer_sdp_utf8: *const c_char,
    user_data: *mut c_void,
    on_video: TrIosVideoCallback,
    on_event: TrEventCallback,
) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        if handle.is_null() || answer_sdp_utf8.is_null() {
            return -1;
        }
        let h = unsafe { &mut *handle };
        let Some(prepared) = h.prepared.take() else {
            return -2;
        };
        let Ok(ans) = unsafe { CStr::from_ptr(answer_sdp_utf8) }.to_str() else {
            return -3;
        };
        let bridge = IosCallbackBridge {
            user_data: SendPtr(user_data),
            on_video,
            on_event,
        };
        match prepared.start_with_answer(ans, bridge) {
            Ok(run) => {
                h.running = Some(run);
                0
            }
            Err(_) => -4,
        }
    }))
    .unwrap_or(-99)
}

fn with_running<F: FnOnce(&RunningRtcHandle)>(handle: *mut TrSessionHandle, f: F) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if !handle.is_null() {
            let h = unsafe { &*handle };
            if let Some(run) = &h.running {
                f(run);
            }
        }
    }));
}

#[unsafe(no_mangle)]
pub extern "C" fn tr_session_notify_first_frame_decoded(handle: *mut TrSessionHandle) {
    with_running(handle, |r| r.send_cmd(EngineCommand::NotifyFirstFrameDecoded));
}

#[unsafe(no_mangle)]
pub extern "C" fn tr_session_request_keyframe(handle: *mut TrSessionHandle) {
    with_running(handle, |r| r.send_cmd(EngineCommand::RequestKeyframe));
}

#[unsafe(no_mangle)]
pub extern "C" fn tr_session_pointer_move(handle: *mut TrSessionHandle, x_norm: f32, y_norm: f32) {
    with_running(handle, |r| {
        r.send_cmd(EngineCommand::PointerMove { x: x_norm, y: y_norm })
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn tr_session_mouse_button(
    handle: *mut TrSessionHandle,
    down: bool,
    button: u8,
    x_norm: f32,
    y_norm: f32,
) {
    if let Some(btn) = MouseButton::from_u8(button) {
        with_running(handle, |r| {
            r.send_cmd(EngineCommand::MouseButton {
                down,
                btn,
                x: x_norm,
                y: y_norm,
            })
        });
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tr_session_wheel(
    handle: *mut TrSessionHandle,
    dx: f32,
    dy: f32,
    pixel_units: bool,
) {
    with_running(handle, |r| {
        r.send_cmd(EngineCommand::Wheel {
            dx,
            dy,
            pixel_units,
            with_cursor: true,
        })
    });
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn tr_session_key(
    handle: *mut TrSessionHandle,
    down: bool,
    repeat: bool,
    w3c_code_utf8: *const c_char,
) {
    if w3c_code_utf8.is_null() {
        return;
    }
    if let Ok(code) = unsafe { CStr::from_ptr(w3c_code_utf8) }.to_str() {
        let owned = code.to_string();
        with_running(handle, |r| {
            r.send_cmd(EngineCommand::Key {
                down,
                repeat,
                code: owned,
            })
        });
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tr_session_set_modifiers(handle: *mut TrSessionHandle, mods: u8) {
    with_running(handle, |r| r.send_cmd(EngineCommand::SetModifiers { mods }));
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn tr_session_text_input(handle: *mut TrSessionHandle, text_utf8: *const c_char) {
    if text_utf8.is_null() {
        return;
    }
    if let Ok(txt) = unsafe { CStr::from_ptr(text_utf8) }.to_str() {
        let owned = txt.to_string();
        with_running(handle, |r| r.send_cmd(EngineCommand::TextInput { text: owned }));
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tr_session_send_sas(handle: *mut TrSessionHandle) {
    with_running(handle, |r| r.send_cmd(EngineCommand::SendWindowsSas));
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn tr_session_destroy(handle: *mut TrSessionHandle) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if !handle.is_null() {
            let mut boxed = unsafe { Box::from_raw(handle) };
            if let Some(run) = boxed.running.take() {
                run.shutdown();
            }
        }
    }));
}

#[cfg(any(target_os = "android", feature = "host-typecheck"))]
mod android_jni;
