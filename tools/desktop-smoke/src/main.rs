use std::env;
use std::process::ExitCode;
use std::sync::mpsc;
use std::time::{Duration, Instant};
use tr_proto::control::InboundHostMessage;
use tr_proto::signaling::{
    AuthRequest, NormalizedEndpoint, OfferRequest, OfferResponse, StatusResponse,
    VERIFIED_HOST_VERSION,
};
use tr_proto::video::ParsedAccessUnit;
use tr_proto::wire::MouseButton;
use tr_rtc::engine::{EngineCommand, PreparedRtcSession, SessionCallbacks, SessionEndReason};
use tr_rtc::net_probe::{UdpBindPolicy, bind_session_udp, enumerate_local_interfaces};

enum SmokeEvent {
    Connected,
    Keyframe { codec: String, bytes: usize, has_params: bool },
    Frame { bytes: usize },
    HostMsg(InboundHostMessage),
    Error(String),
    ConnectionLost,
}

/// 結束碼。0 只代表「連上了而且至少收到一張關鍵幀」，不代表各模式要觀察的行為正確（那要看主機那邊）
const EXIT_OK: u8 = 0;
/// 引擎回報錯誤
const EXIT_ENGINE_ERROR: u8 = 2;
/// 整段時間內沒有收到任何關鍵幀
const EXIT_NO_KEYFRAME: u8 = 3;
/// 連線在觀察時間內中斷
const EXIT_CONNECTION_LOST: u8 = 4;

const MODE_TWO_MOVES: &str = "two-moves";
/// 舊名稱。這個模式從來沒有送出亂序的封包，只是依序送兩個移動
const MODE_TWO_MOVES_OLD_NAME: &str = "out-of-order-hover";

/// 回傳（實際的模式名稱, 是不是用了舊名稱）
fn resolve_mode(arg: &str) -> (&str, bool) {
    if arg == MODE_TWO_MOVES_OLD_NAME {
        (MODE_TWO_MOVES, true)
    } else {
        (arg, false)
    }
}

fn exit_code(keyframes: usize, engine_error: bool, connection_lost: bool) -> u8 {
    if engine_error {
        EXIT_ENGINE_ERROR
    } else if connection_lost {
        EXIT_CONNECTION_LOST
    } else if keyframes == 0 {
        EXIT_NO_KEYFRAME
    } else {
        EXIT_OK
    }
}

/// 觀察幾秒：預設 8，TAILDESK_SMOKE_SECS 可以改成 1 到 120
fn observe_secs(raw: Option<&str>) -> u64 {
    raw.and_then(|v| v.trim().parse::<u64>().ok())
        .filter(|v| (1..=120).contains(v))
        .unwrap_or(8)
}

struct SmokeCallbacks {
    tx: mpsc::Sender<SmokeEvent>,
    /// 設了 TAILDESK_DUMP_ANNEXB 才有：從第一張關鍵幀開始，把收到的 Annex B 原樣接著寫進這個檔
    dump: Option<std::fs::File>,
    dump_started: bool,
}

impl SessionCallbacks for SmokeCallbacks {
    fn on_video_frame(&mut self, annexb: &[u8], au: &ParsedAccessUnit<'_>, _pts: u64) {
        if let Some(f) = self.dump.as_mut() {
            // 解碼器要從關鍵幀開始才解得出畫面，之前的差異幀不寫
            if au.is_keyframe {
                self.dump_started = true;
            }
            if self.dump_started {
                use std::io::Write;
                let _ = f.write_all(annexb);
            }
        }
        if au.is_keyframe {
            let _ = self.tx.send(SmokeEvent::Keyframe {
                codec: format!("{:?}", au.codec),
                bytes: annexb.len(),
                has_params: au.has_complete_param_sets(),
            });
        } else {
            let _ = self.tx.send(SmokeEvent::Frame { bytes: annexb.len() });
        }
    }
    fn on_host_message(&mut self, msg: InboundHostMessage) {
        let _ = self.tx.send(SmokeEvent::HostMsg(msg));
    }
    fn on_connection_state(&mut self, connected: bool) {
        if connected {
            let _ = self.tx.send(SmokeEvent::Connected);
        }
    }
    fn on_error(&mut self, reason: String) {
        let _ = self.tx.send(SmokeEvent::Error(reason));
    }
    fn on_session_ended(&mut self, reason: SessionEndReason) {
        // 引擎錯誤已經由 on_error 送過了
        if reason == SessionEndReason::ConnectionLost {
            let _ = self.tx.send(SmokeEvent::ConnectionLost);
        }
    }
}

/// 用法：
/// cargo run -p desktop-smoke -- <url> [normal|hold-video-ready|two-moves|kill-held-input]
///
/// 環境變數：TAILDESK_DUMP_ANNEXB=<檔案> 把收到的影像原樣存下來（可以用 ffmpeg 解成圖）；
/// TAILDESK_SMOKE_SECS=<秒> 改觀察時間。
///
/// 結束碼：0 至少收到一張關鍵幀；1 連線前的步驟失敗；2 引擎錯誤；3 沒有關鍵幀；4 連線中斷。
/// `kill-held-input` 是故意硬結束的，固定回 0。
fn main() -> Result<ExitCode, Box<dyn std::error::Error>> {
    let args: Vec<String> = env::args().collect();
    if args.len() < 2 {
        eprintln!("Usage: desktop-smoke <http(s)://host:port/?token=...> [normal|hold-video-ready|two-moves|kill-held-input]");
        std::process::exit(1);
    }
    let endpoint = NormalizedEndpoint::parse(&args[1])?;
    let (mode, old_name) = resolve_mode(args.get(2).map(String::as_str).unwrap_or("normal"));
    if old_name {
        eprintln!("[M0] Note: '{MODE_TWO_MOVES_OLD_NAME}' is a deprecated alias of '{MODE_TWO_MOVES}'; it sends two moves in order, nothing out of order");
    }

    println!("[M0] Endpoint: {} | Origin: {} | Serve={}", endpoint.base_url, endpoint.origin_header, endpoint.is_tailscale_serve);
    for iface in enumerate_local_interfaces() {
        println!("  [iface] {:10} -> {} (tailscale={})", iface.name, iface.ip, iface.is_tailscale);
    }

    // Termux/musl 無 MagicDNS：TAILDESK_RESOLVE_IP 可指定 host 對應的 Tailscale IP
    let agent = match env::var("TAILDESK_RESOLVE_IP") {
        Ok(ip) => {
            struct StaticResolver(std::net::IpAddr);
            impl ureq::Resolver for StaticResolver {
                fn resolve(&self, netloc: &str) -> std::io::Result<Vec<std::net::SocketAddr>> {
                    let port = netloc
                        .rsplit(':')
                        .next()
                        .and_then(|p| p.parse::<u16>().ok())
                        .unwrap_or(443);
                    Ok(vec![std::net::SocketAddr::new(self.0, port)])
                }
            }
            let parsed: std::net::IpAddr = ip.parse()?;
            ureq::AgentBuilder::new()
                .timeout(Duration::from_secs(6))
                .resolver(StaticResolver(parsed))
                .build()
        }
        Err(_) => ureq::AgentBuilder::new().timeout(Duration::from_secs(6)).build(),
    };
    let mut raw_cookie: Option<String> = None;

    // 1. Direct 模式認證：POST /api/auth 原樣存 Set-Cookie，帶小寫 Origin
    if !endpoint.is_tailscale_serve {
        if let Some(tok) = &endpoint.extracted_token {
            let resp = agent
                .post(&format!("{}/api/auth", endpoint.base_url))
                .set("Origin", &endpoint.origin_header)
                .send_json(serde_json::to_value(AuthRequest { token: tok })?)?;
            if let Some(sc) = resp.header("Set-Cookie") {
                let cookie_kv = sc.split(';').next().unwrap_or("").to_string();
                println!("[M0] Auth 200 OK, captured Cookie header prefix: {}...", cookie_kv.split('=').next().unwrap_or(""));
                raw_cookie = Some(cookie_kv);
            }
        }
    }

    // 2. GET /api/status
    let mut status_req = agent
        .get(&format!("{}/api/status", endpoint.base_url))
        .set("Origin", &endpoint.origin_header);
    if let Some(c) = &raw_cookie {
        status_req = status_req.set("Cookie", c);
    }
    let status: StatusResponse = status_req.call()?.into_json()?;
    println!(
        "[M0] Host='{}' platform={} version='{}' (verified='{}') codecs={:?} displays={}",
        status.name,
        status.platform,
        status.update.current,
        VERIFIED_HOST_VERSION,
        status.codecs,
        status.displays.len()
    );
    let disp = status.primary_or_first_display().ok_or("No displays on host")?;
    println!("[M0] Using display id='{}' ({}x{})", disp.id, disp.width, disp.height);

    // 3. 建立 UDP 與 str0m 0.26.0 Offer
    let (udp_sock, candidates) = bind_session_udp(
        endpoint.is_tailscale_serve,
        UdpBindPolicy::WildcardOsRoute,
        &[],
    )?;
    println!("[M0] Bound UDP candidates: {:?}", candidates);

    let hevc_lvl = if status.supports_hevc() { Some(153) } else { None };
    let mut prepared = PreparedRtcSession::create(udp_sock, &candidates, hevc_lvl, false)?;
    if mode == "hold-video-ready" {
        prepared.hold_video_ready = true;
        println!("[M0] Mode=hold-video-ready: Suppressing 'video-ready' to inspect host keyframe resend cadence");
    }

    let offer_payload = OfferRequest::new_validated(
        prepared.offer_sdp.clone(),
        disp.id.clone(),
        60,
        false,
        false,
        25,
        false,
        hevc_lvl,
        Some((1920, 1080)),
    );

    // 4. POST /api/offer
    let mut offer_http = agent
        .post(&format!("{}/api/offer", endpoint.base_url))
        .set("Origin", &endpoint.origin_header);
    if let Some(c) = &raw_cookie {
        offer_http = offer_http.set("Cookie", c);
    }
    let offer_resp: OfferResponse = offer_http
        .send_json(serde_json::to_value(&offer_payload)?)?
        .into_json()?;
    println!("[M0] Got Answer! sessionID={}", offer_resp.session_id);

    let (ev_tx, ev_rx) = mpsc::channel();
    let dump = match env::var("TAILDESK_DUMP_ANNEXB") {
        Ok(path) if !path.is_empty() => {
            println!("[M0] Dumping received video (Annex B, from the first keyframe) to {path}");
            Some(std::fs::File::create(&path)?)
        }
        _ => None,
    };
    let handle = prepared.start_with_answer(
        &offer_resp.sdp,
        SmokeCallbacks { tx: ev_tx, dump, dump_started: false },
    )?;

    let start = Instant::now();
    let mut keyframe_count = 0usize;
    let mut did_mode_action = false;
    let mut engine_error = false;
    let mut connection_lost = false;

    let observe = observe_secs(env::var("TAILDESK_SMOKE_SECS").ok().as_deref());
    while start.elapsed() < Duration::from_secs(observe) {
        if let Ok(ev) = ev_rx.recv_timeout(Duration::from_millis(200)) {
            match ev {
                SmokeEvent::Connected => println!("[+{:?}] DTLS/ICE Connected!", start.elapsed()),
                SmokeEvent::Keyframe { codec, bytes, has_params } => {
                    keyframe_count += 1;
                    println!(
                        "[+{:?}] KEYFRAME #{} ({}, {} bytes, params={})",
                        start.elapsed(),
                        keyframe_count,
                        codec,
                        bytes,
                        has_params
                    );
                    if keyframe_count == 1 && mode != "hold-video-ready" {
                        handle.send_cmd(EngineCommand::NotifyFirstFrameDecoded);
                    }
                    if !did_mode_action {
                        did_mode_action = true;
                        match mode {
                            MODE_TWO_MOVES => {
                                // 依序送兩個移動，游標應該停在後送的 (0.8, 0.8)。
                                // 兩個都照順序送，所以這裡檢查不到主機會不會丟掉較舊的封包
                                println!("[M0] Sending two moves in order -> cursor should end at bottom-right (0.8, 0.8); check on the host");
                                handle.send_cmd(EngineCommand::PointerMove { x: 0.2, y: 0.2 });
                                handle.send_cmd(EngineCommand::PointerMove { x: 0.8, y: 0.8 });
                            }
                            "kill-held-input" => {
                                println!("[M0] Pressing ShiftLeft + LeftMouseDown, sleeping 300ms, then hard-exiting process (observe host after 6s ICE timeout)!");
                                handle.send_cmd(EngineCommand::Key {
                                    down: true,
                                    repeat: false,
                                    code: "ShiftLeft".to_string(),
                                });
                                handle.send_cmd(EngineCommand::MouseButton {
                                    down: true,
                                    btn: MouseButton::Left,
                                    x: 0.5,
                                    y: 0.5,
                                });
                                std::thread::sleep(Duration::from_millis(300));
                                std::process::exit(0); // 故意不送 Up 也不送 DELETE
                            }
                            _ => {
                                handle.send_cmd(EngineCommand::PointerMove { x: 0.55, y: 0.55 });
                            }
                        }
                    }
                }
                SmokeEvent::Frame { bytes } => {
                    if keyframe_count <= 1 {
                        println!("[+{:?}] Delta frame ({} bytes)", start.elapsed(), bytes);
                    }
                }
                SmokeEvent::HostMsg(m) => println!("[+{:?}] Host DC msg: {:?}", start.elapsed(), m),
                SmokeEvent::Error(e) => {
                    eprintln!("[M0] Engine error: {e}");
                    engine_error = true;
                    break;
                }
                SmokeEvent::ConnectionLost => {
                    eprintln!("[M0] Connection lost");
                    connection_lost = true;
                    break;
                }
            }
        }
    }

    handle.shutdown();
    let mut del_req = agent
        .delete(&format!("{}/api/sessions/{}", endpoint.base_url, offer_resp.session_id))
        .set("Origin", &endpoint.origin_header);
    if let Some(c) = &raw_cookie {
        del_req = del_req.set("Cookie", c);
    }
    let deleted = del_req.call().is_ok();
    println!("[M0] Session DELETE {}. Keyframes received: {}", if deleted { "ok" } else { "failed" }, keyframe_count);
    let code = exit_code(keyframe_count, engine_error, connection_lost);
    match code {
        EXIT_OK => {}
        EXIT_ENGINE_ERROR => eprintln!("[M0] FAILED: engine error (exit {code})"),
        EXIT_CONNECTION_LOST => eprintln!("[M0] FAILED: connection lost (exit {code})"),
        _ => eprintln!("[M0] FAILED: no keyframe received (exit {code})"),
    }
    Ok(ExitCode::from(code))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn success_needs_at_least_one_keyframe_and_no_failure() {
        assert_eq!(exit_code(1, false, false), EXIT_OK);
        assert_eq!(exit_code(0, false, false), EXIT_NO_KEYFRAME);
        assert_eq!(exit_code(5, true, false), EXIT_ENGINE_ERROR);
        assert_eq!(exit_code(5, false, true), EXIT_CONNECTION_LOST);
        // 引擎錯誤優先於其他原因
        assert_eq!(exit_code(0, true, true), EXIT_ENGINE_ERROR);
        for code in [EXIT_ENGINE_ERROR, EXIT_NO_KEYFRAME, EXIT_CONNECTION_LOST] {
            assert_ne!(code, 0);
        }
    }

    #[test]
    fn the_old_mode_name_maps_to_the_new_one() {
        assert_eq!(resolve_mode("out-of-order-hover"), ("two-moves", true));
        assert_eq!(resolve_mode("two-moves"), ("two-moves", false));
        assert_eq!(resolve_mode("normal"), ("normal", false));
        assert_eq!(resolve_mode("kill-held-input"), ("kill-held-input", false));
    }

    #[test]
    fn observe_time_defaults_to_eight_and_stays_in_range() {
        assert_eq!(observe_secs(None), 8);
        assert_eq!(observe_secs(Some("20")), 20);
        assert_eq!(observe_secs(Some(" 3 ")), 3);
        assert_eq!(observe_secs(Some("0")), 8);
        assert_eq!(observe_secs(Some("9999")), 8);
        assert_eq!(observe_secs(Some("abc")), 8);
    }
}
