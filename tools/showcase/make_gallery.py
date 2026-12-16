#!/usr/bin/env python3
"""把模擬器上的真截圖排成 README 用的圖。

    python3 tools/showcase/make_gallery.py docs/showcase/raw docs/showcase

輸入是 CI 在 Android 模擬器和 iOS 模擬器上截下來的 PNG：
  - android-<狀態>.png、ios-<狀態>.png：App 各個狀態的畫面（示範模式的畫面角落有「示範畫面」標籤）
  - real-ios-*.png、real-android-*.png：App 連上真的 TailRemote 主機時截的畫面
  - real-host-*.png：同一時間主機自己的螢幕
這支程式只做排版：加外框、底色、說明文字，不改截圖裡的任何像素內容（只有縮放、轉正和裁圓角）。
連上真主機的圖和示範模式的圖分開排，每張輸出只在最下面用一行小字交代來源。

需要 Pillow 和 Noto Sans CJK（Debian／Ubuntu 的 fonts-noto-cjk）。
"""

from __future__ import annotations

import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

FONT_DIR = Path("/usr/share/fonts/opentype/noto")
TC_INDEX = 3  # Noto Sans CJK TC 在 .ttc 裡的位置

BG = (11, 14, 19)
BG_2 = (18, 24, 38)
SURFACE = (20, 25, 34)
SURFACE_HIGH = (28, 35, 46)
STROKE = (40, 49, 64)
TEXT = (238, 242, 247)
TEXT_2 = (155, 167, 182)
TEXT_3 = (107, 119, 134)
ACCENT = (79, 140, 255)
SUCCESS = (52, 211, 153)
WARNING = (251, 191, 36)

SS = 2  # 先畫兩倍大再縮回來，圓角和斜線才平滑

STATES = [
    ("connect", "連線頁"),
    ("error", "連線失敗的訊息"),
    ("connecting", "連線中"),
    ("reconnecting", "重新連線中"),
    ("unstable", "連線不穩"),
    ("session", "遠端畫面"),
    ("keys", "特殊鍵列"),
    ("settings", "設定"),
]
# 這幾個狀態的畫面是 App 的示範模式（畫面角落自己有「示範畫面」標籤），整張圖最下面交代一次
DEMO_STATES = {"error", "connecting", "reconnecting", "unstable", "session", "keys"}

DEMO_NOTE = "角落標「示範畫面」的是 App 內建的示範模式，沒有連到主機"
REAL_NOTE_IOS = "遠端桌面是真連線：iOS 模擬器用 Direct 模式連上 TailRemote v2.1.0 主機（GitHub Actions 的雲端 Mac）"
REAL_NOTE_ANDROID = "Android 模擬器用 Direct 模式連上 TailRemote v2.1.0 主機（GitHub Actions 的雲端 Windows）"


def font(size: int, bold: bool = False) -> ImageFont.FreeTypeFont:
    name = "NotoSansCJK-Bold.ttc" if bold else "NotoSansCJK-Regular.ttc"
    return ImageFont.truetype(str(FONT_DIR / name), size * SS, index=TC_INDEX)


def s(value: float) -> int:
    return int(round(value * SS))


def backdrop(width: int, height: int) -> Image.Image:
    """深色底，左上和右下各一團很淡的光。"""
    w, h = s(width), s(height)
    base = Image.new("RGB", (w, h), BG)
    glow = Image.new("RGB", (w, h), BG)
    d = ImageDraw.Draw(glow)
    d.ellipse((-w * 0.25, -h * 0.55, w * 0.55, h * 0.55), fill=(24, 40, 78))
    d.ellipse((w * 0.55, h * 0.45, w * 1.2, h * 1.5), fill=(16, 44, 52))
    glow = glow.filter(ImageFilter.GaussianBlur(radius=w * 0.09))
    return Image.blend(base, glow, 0.85)


def rounded_mask(size: tuple[int, int], radius: int) -> Image.Image:
    mask = Image.new("L", size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, size[0] - 1, size[1] - 1), radius=radius, fill=255)
    return mask


def paste_device(
    canvas: Image.Image, shot: Image.Image, x: float, y: float, height: float, screen: bool = False
) -> tuple[int, int]:
    """把一張截圖放進通用的圓角外框，貼在 (x, y)，回傳外框的寬高（未放大的座標）。

    screen=True 是電腦螢幕的樣子：圓角小、邊框細。"""
    ratio = shot.width / shot.height
    inner_h = s(height)
    inner_w = int(round(inner_h * ratio))
    bezel = max(s(height * (0.016 if screen else 0.012)), 4)
    portrait = shot.height >= shot.width
    radius = int((inner_w if portrait else inner_h) * (0.018 if screen else 0.085))
    outer_w, outer_h = inner_w + bezel * 2, inner_h + bezel * 2
    px, py = s(x), s(y)

    # 影子
    pad = s(60)
    shadow = Image.new("L", (outer_w + pad * 2, outer_h + pad * 2), 0)
    ImageDraw.Draw(shadow).rounded_rectangle(
        (pad, pad + s(14), pad + outer_w, pad + outer_h + s(14)), radius=radius + bezel, fill=150
    )
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=s(22)))
    canvas.paste((0, 0, 0), (px - pad, py - pad), shadow)

    # 外框
    frame = Image.new("RGB", (outer_w, outer_h), SURFACE_HIGH)
    ImageDraw.Draw(frame).rounded_rectangle(
        (0, 0, outer_w - 1, outer_h - 1), radius=radius + bezel, outline=STROKE, width=max(SS, 2)
    )
    canvas.paste(frame, (px, py), rounded_mask((outer_w, outer_h), radius + bezel))

    # 截圖本身：只縮放、裁圓角
    scaled = shot.convert("RGB").resize((inner_w, inner_h), Image.LANCZOS)
    canvas.paste(scaled, (px + bezel, py + bezel), rounded_mask((inner_w, inner_h), radius))
    return outer_w // SS, outer_h // SS


def device_width(shot: Image.Image, height: float) -> float:
    return height * shot.width / shot.height + height * 0.024


def text(d: ImageDraw.ImageDraw, xy: tuple[float, float], value: str, size: int, color, bold=False, anchor="la") -> None:
    d.text((s(xy[0]), s(xy[1])), value, font=font(size, bold), fill=color, anchor=anchor)


def text_width(value: str, size: int, bold=False) -> float:
    return font(size, bold).getlength(value) / SS


def pill(d: ImageDraw.ImageDraw, x: float, y: float, value: str, size: int = 22, color=ACCENT) -> float:
    """小標籤，回傳寬度。"""
    pad_x, height = 18, size + 22
    width = text_width(value, size, True) + pad_x * 2
    tint = tuple(int(BG[i] + (color[i] - BG[i]) * 0.16) for i in range(3))
    d.rounded_rectangle((s(x), s(y), s(x + width), s(y + height)), radius=s(height / 2), fill=tint, outline=color, width=SS)
    text(d, (x + width / 2, y + height / 2 - 1), value, size, color, bold=True, anchor="mm")
    return width


def finish(canvas: Image.Image, path: Path) -> None:
    out = canvas.resize((canvas.width // SS, canvas.height // SS), Image.LANCZOS)
    out.save(path, optimize=True)
    print(f"{path}  {out.width}x{out.height}  {path.stat().st_size} bytes")


def load(raw: Path, name: str) -> Image.Image | None:
    path = raw / name
    return Image.open(path) if path.exists() else None


def first(raw: Path, *names: str) -> Image.Image | None:
    for name in names:
        shot = load(raw, name)
        if shot is not None:
            return shot
    return None


def footnote(d: ImageDraw.ImageDraw, x: float, y: float, *parts: str, size: int = 22) -> None:
    """整張圖唯一的一行來源說明。"""
    text(d, (x, y), "　".join(part for part in parts if part), size, TEXT_3)


# ---------------------------------------------------------------------------


def make_hero(raw: Path, out: Path) -> None:
    width, height = 2400, 1260
    canvas = backdrop(width, height)
    d = ImageDraw.Draw(canvas)

    text(d, (130, 230), "TailDesk", 150, TEXT, bold=True)
    text(d, (136, 450), "TailRemote 主機的手機用戶端", 54, TEXT)
    text(d, (136, 532), "Android 和 iOS 各一個原生 App，共用一份 Rust 核心", 36, TEXT_2)

    x = 136.0
    for label, color in (("Android", SUCCESS), ("iOS", ACCENT), ("Rust 核心", WARNING), ("AGPL-3.0-only", TEXT_2)):
        x += pill(d, x, 640, label, 26, color) + 16

    land = first(raw, "real-ios-landscape.png")
    port = first(raw, "real-ios-typed.png", "real-ios-session.png")
    host = first(raw, "real-host-mac.png")
    real = land is not None or port is not None
    if land is not None and land.width > land.height:
        w, h = paste_device(canvas, land, 1040, 150, 540)
        text(d, (1040 + w / 2, 150 + h + 18), "iPhone 橫放 · 遠端的 Mac 桌面", 22, TEXT_3, anchor="ma")
    if host is not None:
        w, h = paste_device(canvas, host, 1040, 790, 330, screen=True)
        text(d, (1040 + w + 26, 790 + 120), "主機自己的螢幕", 26, TEXT_2)
        text(d, (1040 + w + 26, 790 + 162), "手機打的字出現在這份文件裡", 22, TEXT_3)
    if port is not None:
        w, h = paste_device(canvas, port, 1960, 300, 860)
        text(d, (1960 + w / 2, 300 + h + 18), "iPhone 直放", 22, TEXT_3, anchor="ma")
    if not real:
        # 沒有真連線的圖就退回示範模式的畫面，而且照實寫
        shots = [
            (load(raw, "android-connect.png"), 1090, 190, 880, "Android · 連線頁"),
            (load(raw, "ios-keys.png"), 1560, 110, 1010, "iOS · 特殊鍵列"),
        ]
        for shot, sx, sy, sh, label in shots:
            if shot is None:
                continue
            w, h = paste_device(canvas, shot, sx, sy, sh)
            text(d, (sx + w / 2, sy + h + 22), label, 22, TEXT_3, anchor="ma")
    footnote(d, 136, height - 70, REAL_NOTE_IOS if real else DEMO_NOTE)
    finish(canvas, out / "hero.png")


def make_real(raw: Path, out: Path) -> None:
    """連上真主機的那幾張：手機畫面和同一時間主機自己的螢幕並排。"""
    phones = [
        (first(raw, "real-ios-session.png"), "連上之後", "手機上看到遠端的桌面"),
        (first(raw, "real-ios-typed.png"), "從手機打字", "字出現在主機的文件裡"),
        (first(raw, "real-ios-keys.png"), "特殊鍵列", "Ctrl、Alt、方向鍵這些"),
    ]
    phones = [item for item in phones if item[0] is not None]
    host = first(raw, "real-host-mac.png")
    if not phones:
        return
    cell_h, margin, gap, top = 820, 110, 70, 250
    widths = [device_width(shot, cell_h) for shot, _, _ in phones]
    host_h = 600
    host_w = device_width(host, host_h) if host is not None else 0
    width = int(margin * 2 + sum(widths) + gap * (len(phones) - 1) + (host_w + gap + 30 if host is not None else 0))
    height = int(top + cell_h + 230)
    canvas = backdrop(width, height)
    d = ImageDraw.Draw(canvas)
    text(d, (margin, 70), "連上真的主機", 60, TEXT, bold=True)
    text(d, (margin, 160), "iOS 模擬器裡的 TailDesk，用 Direct 模式連上 TailRemote v2.1.0", 26, TEXT_2)
    x = float(margin)
    for (shot, label, note), w in zip(phones, widths):
        fw, fh = paste_device(canvas, shot, x, top, cell_h)
        text(d, (x + fw / 2, top + fh + 20), label, 30, TEXT, bold=True, anchor="ma")
        text(d, (x + fw / 2, top + fh + 64), note, 21, TEXT_3, anchor="ma")
        x += w + gap
    if host is not None:
        x += 30
        y = top + (cell_h - host_h) / 2
        fw, fh = paste_device(canvas, host, x, y, host_h, screen=True)
        text(d, (x + fw / 2, y + fh + 20), "主機自己的螢幕", 30, TEXT, bold=True, anchor="ma")
        text(d, (x + fw / 2, y + fh + 64), "同一時間在主機上截的", 21, TEXT_3, anchor="ma")
    footnote(d, margin, height - 64, "真截圖，只加了外框和說明文字。主機是 GitHub Actions 的雲端 Mac，桌面上的視窗是測試時開的")
    finish(canvas, out / "real-session.png")


def make_grid(raw: Path, out: Path, platform: str, title: str, source: str) -> None:
    shots = [(state, label, load(raw, f"{platform}-{state}.png")) for state, label in STATES]
    shots = [item for item in shots if item[2] is not None]
    if not shots:
        return
    columns = 4
    rows = (len(shots) + columns - 1) // columns
    cell_h = 760
    cell_w = max(device_width(item[2], cell_h) for item in shots)
    gap_x, margin = 70, 110
    top, row_gap = 250, 100
    width = int(margin * 2 + columns * cell_w + (columns - 1) * gap_x)
    height = int(top + rows * (cell_h + row_gap) + 90)
    canvas = backdrop(width, height)
    d = ImageDraw.Draw(canvas)

    text(d, (margin, 70), title, 60, TEXT, bold=True)
    text(d, (margin, 160), source, 26, TEXT_2)

    for i, (state, label, shot) in enumerate(shots):
        col, row = i % columns, i // columns
        w = device_width(shot, cell_h)
        x = margin + col * (cell_w + gap_x) + (cell_w - w) / 2
        y = top + row * (cell_h + row_gap)
        fw, fh = paste_device(canvas, shot, x, y, cell_h)
        cx = x + fw / 2
        text(d, (cx, y + fh + 20), label, 30, TEXT, bold=True, anchor="ma")
    footnote(d, margin, height - 64, "模擬器上的真截圖，只加了外框和說明文字。" + DEMO_NOTE)
    finish(canvas, out / f"{platform}-screens.png")


def make_landscape(raw: Path, out: Path) -> None:
    shots = [
        (first(raw, "real-ios-landscape.png"), "iPhone · 遠端的 Mac 桌面", True),
        (load(raw, "android-land-session.png"), "Android · 遠端畫面", False),
        (load(raw, "android-land-keys.png"), "Android · 特殊鍵列", False),
    ]
    # 只收真的橫向（寬大於高）的截圖，模擬器沒轉成功的不拿來充數
    shots = [item for item in shots if item[0] is not None and item[0].width > item[0].height][:2]
    if not shots:
        return
    cell_h, margin, gap = 470, 110, 80
    widths = [device_width(shot, cell_h) for shot, _, _ in shots]
    width = int(margin * 2 + sum(widths) + gap * (len(shots) - 1))
    height = 250 + cell_h + 170
    canvas = backdrop(width, height)
    d = ImageDraw.Draw(canvas)
    text(d, (margin, 70), "橫放", 60, TEXT, bold=True)
    text(d, (margin, 160), "手機轉橫，遠端畫面跟著放大", 26, TEXT_2)
    x = float(margin)
    for (shot, label, _), w in zip(shots, widths):
        fw, fh = paste_device(canvas, shot, x, 250, cell_h)
        text(d, (x + fw / 2, 250 + fh + 20), label, 30, TEXT, bold=True, anchor="ma")
        x += w + gap
    has_real = any(real for _, _, real in shots)
    has_demo = any(not real for _, _, real in shots)
    footnote(
        d,
        margin,
        height - 60,
        "模擬器上的真截圖。" + ("Mac 桌面那張是連上真主機截的。" if has_real else "") + (DEMO_NOTE if has_demo else ""),
    )
    finish(canvas, out / "landscape.png")


def make_tour(raw: Path, out: Path) -> None:
    """Android 和 iOS 並排、一個狀態一格的輪播。每一格都是靜止的截圖，不是錄影。"""
    global SS
    saved, SS = SS, 1
    try:
        width, height, device_h = 1080, 1010, 760
        frames: list[Image.Image] = []
        durations: list[int] = []
        previous: Image.Image | None = None
        for index, (state, label) in enumerate(STATES):
            a = load(raw, f"android-{state}.png")
            i = load(raw, f"ios-{state}.png")
            if a is None and i is None:
                continue
            canvas = backdrop(width, height)
            d = ImageDraw.Draw(canvas)
            text(d, (60, 38), label, 40, TEXT, bold=True)
            text(d, (width - 60, 54), f"{index + 1} / {len(STATES)}", 22, TEXT_3, anchor="ra")
            pair = [(a, "Android 模擬器"), (i, "iOS 模擬器")]
            pair = [item for item in pair if item[0] is not None]
            total = sum(device_width(shot, device_h) for shot, _ in pair) + 90 * (len(pair) - 1)
            x = (width - total) / 2
            for shot, name in pair:
                fw, fh = paste_device(canvas, shot, x, 120, device_h)
                text(d, (x + fw / 2, 120 + fh + 14), name, 20, TEXT_2, anchor="ma")
                x += device_width(shot, device_h) + 90
            text(d, (width / 2, height - 44), "靜止截圖的輪播，不是錄影。" + DEMO_NOTE, 18, TEXT_3, anchor="ma")
            if previous is not None:
                for step in (0.33, 0.66):
                    frames.append(Image.blend(previous, canvas, step))
                    durations.append(70)
            frames.append(canvas)
            durations.append(2200)
            previous = canvas
        if not frames:
            return
        palette = frames[0].quantize(colors=128, method=Image.MEDIANCUT, dither=Image.NONE)
        quantized = [frame.quantize(palette=palette, dither=Image.NONE) for frame in frames]
        path = out / "tour.gif"
        quantized[0].save(path, save_all=True, append_images=quantized[1:], duration=durations, loop=0, optimize=True)
        print(f"{path}  {width}x{height}  {len(frames)} frames  {path.stat().st_size} bytes")
    finally:
        SS = saved


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    raw, out = Path(sys.argv[1]), Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    make_hero(raw, out)
    make_real(raw, out)
    make_grid(raw, out, "android", "Android", "Android 14 模擬器（API 34，x86_64），GitHub Actions 上截的")
    make_grid(raw, out, "ios", "iOS", "iPhone 模擬器，GitHub Actions 的 macOS 機器上截的")
    make_landscape(raw, out)
    make_tour(raw, out)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
