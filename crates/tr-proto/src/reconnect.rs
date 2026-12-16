//! 斷線後的重連排程。純函式，不碰時間也不碰網路。
//!
//! 每一次重連都是全新的 offer 加新的工作階段，舊的工作階段由 App 層用 DELETE 關掉；
//! 這裡只回答「第 n 次要等多久、還要不要再試」。
//!
//! 間隔沿用本專案原本就有的退避（500 ms × 2^n，上限 30 秒），不是官方用戶端的那張表。
//! 官方用戶端的數字是它自己的選擇，主機沒有要求。

/// 退避的起點。本專案自己取的值。
pub const RECONNECT_BASE_DELAY_MS: u64 = 500;
/// 單次等待的上限。本專案自己取的值。
pub const RECONNECT_MAX_DELAY_MS: u64 = 30_000;
/// Direct 模式每次至少等這麼久。本專案自己取的值。
pub const RECONNECT_DIRECT_MIN_DELAY_MS: u64 = 2_000;
/// 累計等待超過這個值就不再重連。本專案自己取的值，還沒在真機上量過。
/// 只算排定的等待時間，不含每次嘗試本身花掉的時間。
pub const RECONNECT_GIVE_UP_AFTER_MS: u64 = 180_000;

/// 第 `attempt` 次（從 0 起算）重連前要等的毫秒數，不看總預算。
pub fn backoff_delay_ms(attempt: u32, is_direct_mode: bool) -> u64 {
    let base = RECONNECT_BASE_DELAY_MS
        .saturating_mul(1u64 << attempt.min(6))
        .min(RECONNECT_MAX_DELAY_MS);
    if is_direct_mode {
        base.max(RECONNECT_DIRECT_MIN_DELAY_MS)
    } else {
        base
    }
}

/// 第 `attempt` 次（從 0 起算）重連前要等的毫秒數；`None` 代表累計等待已超過
/// [`RECONNECT_GIVE_UP_AFTER_MS`]，該放棄並告訴使用者。
pub fn next_reconnect_delay_ms(attempt: u32, is_direct_mode: bool) -> Option<u64> {
    let mut waited = 0u64;
    // 每次至少等 RECONNECT_BASE_DELAY_MS，所以這個迴圈最多跑「預算 ÷ 起點」圈就會離開
    for n in 0..=attempt {
        let delay = backoff_delay_ms(n, is_direct_mode);
        waited = waited.saturating_add(delay);
        if waited > RECONNECT_GIVE_UP_AFTER_MS {
            return None;
        }
        if n == attempt {
            return Some(delay);
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn serve_mode_doubles_from_the_base_up_to_the_cap() {
        let delays: Vec<u64> = (0..8).map(|n| backoff_delay_ms(n, false)).collect();
        assert_eq!(delays, vec![500, 1000, 2000, 4000, 8000, 16000, 30000, 30000]);
    }

    #[test]
    fn direct_mode_never_waits_less_than_its_floor() {
        let delays: Vec<u64> = (0..5).map(|n| backoff_delay_ms(n, true)).collect();
        assert_eq!(delays, vec![2000, 2000, 2000, 4000, 8000]);
    }

    #[test]
    fn schedule_stops_once_the_budget_is_spent() {
        // 0.5+1+2+4+8+16+30 = 61.5 秒，之後每次 30 秒：第 9 次累計 151.5 秒，第 10 次 181.5 秒
        assert_eq!(next_reconnect_delay_ms(0, false), Some(500));
        assert_eq!(next_reconnect_delay_ms(9, false), Some(30_000));
        assert_eq!(next_reconnect_delay_ms(10, false), None);
        assert_eq!(next_reconnect_delay_ms(11, false), None);

        let total: u64 = (0..)
            .map_while(|n| next_reconnect_delay_ms(n, false))
            .sum();
        assert!(total <= RECONNECT_GIVE_UP_AFTER_MS);
        assert!(total + RECONNECT_MAX_DELAY_MS > RECONNECT_GIVE_UP_AFTER_MS);
    }

    #[test]
    fn huge_attempt_numbers_return_quickly() {
        assert_eq!(next_reconnect_delay_ms(u32::MAX, false), None);
        assert_eq!(next_reconnect_delay_ms(u32::MAX, true), None);
        assert_eq!(backoff_delay_ms(u32::MAX, false), RECONNECT_MAX_DELAY_MS);
    }
}
