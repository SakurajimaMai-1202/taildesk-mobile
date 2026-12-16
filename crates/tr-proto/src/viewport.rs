//! 影像畫面在 View 裡的位置，以及 View 座標換算成輸入封包要的畫面比例座標。
//!
//! 輸入封包的 x、y 是相對於「影像畫面」的比例，不是相對於 View。影像用等比例縮放
//! 放進 View 時上下或左右會留黑邊，所以觸控點要先扣掉黑邊再換算。
//! 這裡只處理等比例置中（aspect fit）；App 自己做的本地縮放、平移要先還原再丟進來。

/// 影像畫面在 View 座標系裡佔的矩形（跟 View 同單位）
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PictureRect {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
}

/// 換算後的畫面比例座標。`inside` 為 false 代表點落在黑邊上，座標已夾到畫面邊緣
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct VideoPoint {
    pub x_norm: f32,
    pub y_norm: f32,
    pub inside: bool,
}

/// 影像 (video_w × video_h) 等比例置中放進 View (view_w × view_h) 後的矩形。
/// 任何一邊是 0、負數或不是有限值就回 `None`。
pub fn video_rect_in_view(video_w: u32, video_h: u32, view_w: f32, view_h: f32) -> Option<PictureRect> {
    if video_w == 0 || video_h == 0 {
        return None;
    }
    if !view_w.is_finite() || !view_h.is_finite() || view_w <= 0.0 || view_h <= 0.0 {
        return None;
    }
    let (vw, vh) = (f64::from(video_w), f64::from(video_h));
    let (cw, ch) = (f64::from(view_w), f64::from(view_h));
    let scale = (cw / vw).min(ch / vh);
    // 乘回去可能因為浮點誤差比 View 大一點點，夾住之後 x、y 才不會變成極小的負數
    let (w, h) = ((vw * scale).min(cw), (vh * scale).min(ch));
    Some(PictureRect {
        x: ((cw - w) / 2.0) as f32,
        y: ((ch - h) / 2.0) as f32,
        width: w as f32,
        height: h as f32,
    })
}

/// View 上的一點換成畫面比例座標（0 是左或上緣，1 是右或下緣）。
/// 矩形沒有面積或座標不是有限值就回 `None`。
pub fn view_point_to_video(rect: &PictureRect, view_x: f32, view_y: f32) -> Option<VideoPoint> {
    let finite = rect.x.is_finite() && rect.y.is_finite() && rect.width.is_finite() && rect.height.is_finite();
    if !finite || rect.width <= 0.0 || rect.height <= 0.0 || !view_x.is_finite() || !view_y.is_finite() {
        return None;
    }
    let nx = (f64::from(view_x) - f64::from(rect.x)) / f64::from(rect.width);
    let ny = (f64::from(view_y) - f64::from(rect.y)) / f64::from(rect.height);
    let inside = (0.0..=1.0).contains(&nx) && (0.0..=1.0).contains(&ny);
    Some(VideoPoint {
        x_norm: nx.clamp(0.0, 1.0) as f32,
        y_norm: ny.clamp(0.0, 1.0) as f32,
        inside,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn close(a: f32, b: f32) -> bool {
        (a - b).abs() < 1e-3
    }

    #[test]
    fn wide_video_in_a_tall_view_is_letterboxed() {
        let r = video_rect_in_view(1920, 1080, 1080.0, 2400.0).unwrap();
        assert!(close(r.x, 0.0));
        assert!(close(r.width, 1080.0));
        assert!(close(r.height, 607.5));
        assert!(close(r.y, (2400.0 - 607.5) / 2.0));
    }

    #[test]
    fn tall_video_in_a_wide_view_is_pillarboxed() {
        let r = video_rect_in_view(1080, 1920, 2000.0, 1000.0).unwrap();
        assert!(close(r.y, 0.0));
        assert!(close(r.height, 1000.0));
        assert!(close(r.width, 562.5));
        assert!(close(r.x, (2000.0 - 562.5) / 2.0));
    }

    #[test]
    fn the_rectangle_never_leaves_the_view() {
        // 1000 / 1920 * 1920 在浮點數裡會比 1000 大一點點
        let r = video_rect_in_view(1920, 1080, 1000.0, 1000.0).unwrap();
        assert_eq!((r.x, r.y, r.width, r.height), (0.0, 218.75, 1000.0, 562.5));
        for (vw, vh) in [(1920u32, 1080u32), (1366, 768), (2560, 1600), (1080, 2340), (3, 7), (4096, 2160)] {
            for (cw, ch) in [(1000.0f32, 1000.0f32), (411.4, 914.3), (1707.0, 960.0), (0.1, 3000.0)] {
                let r = video_rect_in_view(vw, vh, cw, ch).unwrap();
                assert!(r.x >= 0.0 && r.y >= 0.0, "{vw}x{vh} in {cw}x{ch}: {r:?}");
                assert!(r.width <= cw && r.height <= ch, "{vw}x{vh} in {cw}x{ch}: {r:?}");
            }
        }
    }

    #[test]
    fn same_aspect_fills_the_view() {
        let r = video_rect_in_view(2560, 1440, 1280.0, 720.0).unwrap();
        assert_eq!(r, PictureRect { x: 0.0, y: 0.0, width: 1280.0, height: 720.0 });
    }

    #[test]
    fn invalid_sizes_are_rejected() {
        assert!(video_rect_in_view(0, 1080, 100.0, 100.0).is_none());
        assert!(video_rect_in_view(1920, 0, 100.0, 100.0).is_none());
        assert!(video_rect_in_view(1920, 1080, 0.0, 100.0).is_none());
        assert!(video_rect_in_view(1920, 1080, 100.0, -1.0).is_none());
        assert!(video_rect_in_view(1920, 1080, f32::NAN, 100.0).is_none());
        assert!(video_rect_in_view(1920, 1080, f32::INFINITY, 100.0).is_none());
    }

    #[test]
    fn points_map_relative_to_the_picture_not_the_view() {
        let r = video_rect_in_view(1920, 1080, 1080.0, 2400.0).unwrap();
        let center = view_point_to_video(&r, 540.0, 1200.0).unwrap();
        assert!(center.inside);
        assert!(close(center.x_norm, 0.5) && close(center.y_norm, 0.5));

        let top_left = view_point_to_video(&r, r.x, r.y).unwrap();
        assert!(top_left.inside);
        assert!(close(top_left.x_norm, 0.0) && close(top_left.y_norm, 0.0));

        let bottom_right = view_point_to_video(&r, r.x + r.width, r.y + r.height).unwrap();
        assert!(bottom_right.inside);
        assert!(close(bottom_right.x_norm, 1.0) && close(bottom_right.y_norm, 1.0));
    }

    #[test]
    fn points_on_the_bars_are_clamped_and_flagged() {
        let r = video_rect_in_view(1920, 1080, 1080.0, 2400.0).unwrap();
        let above = view_point_to_video(&r, 270.0, 10.0).unwrap();
        assert!(!above.inside);
        assert!(close(above.x_norm, 0.25));
        assert_eq!(above.y_norm, 0.0);

        let below = view_point_to_video(&r, 5000.0, 2399.0).unwrap();
        assert!(!below.inside);
        assert_eq!((below.x_norm, below.y_norm), (1.0, 1.0));
    }

    #[test]
    fn degenerate_rect_or_point_is_rejected() {
        let zero = PictureRect { x: 0.0, y: 0.0, width: 0.0, height: 10.0 };
        assert!(view_point_to_video(&zero, 1.0, 1.0).is_none());
        let r = video_rect_in_view(16, 9, 160.0, 90.0).unwrap();
        assert!(view_point_to_video(&r, f32::NAN, 1.0).is_none());
        assert!(view_point_to_video(&r, 1.0, f32::NEG_INFINITY).is_none());
    }
}
