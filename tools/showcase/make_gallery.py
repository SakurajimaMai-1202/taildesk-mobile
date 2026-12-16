#!/usr/bin/env python3
"""把模擬器上的真截圖排成 README 用的圖。

    python3 tools/showcase/make_gallery.py docs/showcase/raw docs/showcase

輸入是 CI 在 Android 模擬器和 iOS 模擬器上截下來的 PNG：
  - android-<狀態>.png、ios-<狀態>.png：App 各個狀態的畫面（示範模式的畫面角落有「示範畫面」標籤）
  - real-ios-*.png、real-android-*.png：App 連上真的 TailRemote 主機時截的畫面
  - real-host-*.png：同一時間主機自己的螢幕
這支程式只做排版：加外框、底色、說明文字，不改截圖裡的任何像素內容（只有縮放、轉正和裁圓角）。
連上真主機的圖和示範模式的圖分開排，每張輸出只在最下面用小字交代來源。
圖上的字是英文（文件以英文為主）；截圖裡 App 自己的字是什麼語言就是什麼語言，這裡不動。

需要 Pillow 和一套拉丁字型：依序找 Inter（Debian／Ubuntu 的 fonts-inter）、Noto Sans、Liberation Sans、
DejaVu Sans，都沒有就用 Noto Sans CJK 自己的拉丁字。
"""

from __future__ import annotations

import sys
from functools import lru_cache
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

# 拉丁字型，(一般體, 粗體)。照順序找，第一組兩個檔都在的就用
LATIN_FONTS = [
    # Debian／Ubuntu
    ("/usr/share/fonts/opentype/inter/Inter-Regular.otf", "/usr/share/fonts/opentype/inter/Inter-Bold.otf"),
    ("/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf", "/usr/share/fonts/truetype/noto/NotoSans-Bold.ttf"),
    (
        "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
        "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
    ),
    ("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"),
    # Arch
    ("/usr/share/fonts/noto/NotoSans-Regular.ttf", "/usr/share/fonts/noto/NotoSans-Bold.ttf"),
    ("/usr/share/fonts/liberation/LiberationSans-Regular.ttf", "/usr/share/fonts/liberation/LiberationSans-Bold.ttf"),
    ("/usr/share/fonts/TTF/DejaVuSans.ttf", "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf"),
    # macOS
    ("/System/Library/Fonts/Supplemental/Arial.ttf", "/System/Library/Fonts/Supplemental/Arial Bold.ttf"),
]
# 中文字型，(一般體, 粗體)。找不到拉丁字型時拿它的拉丁字頂著
CJK_FONTS = [
    ("/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc", "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc"),
    ("/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc", "/usr/share/fonts/noto-cjk/NotoSansCJK-Bold.ttc"),
]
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
    ("connect", "Connect screen"),
    ("error", "Connection error message"),
    ("connecting", "Connecting"),
    ("reconnecting", "Reconnecting"),
    ("unstable", "Unstable connection"),
    ("session", "Remote screen"),
    ("keys", "Special key row"),
    ("settings", "Settings"),
]
# 這幾個狀態的畫面是 App 的示範模式（畫面角落自己有「示範畫面」標籤），整張圖最下面交代一次
DEMO_STATES = {"error", "connecting", "reconnecting", "unstable", "session", "keys"}

# 截圖是 App 的英文介面，角落的標籤是「Demo screen」；說明裡照這個字寫，讀的人才對得上
DEMO_TAG_EN = "Demo screen"
REAL_NOTE_IOS = (
    "The remote desktop is a live session: the iOS simulator is connected in Direct mode "
    "to a TailRemote v2.1.0 host (a GitHub Actions macOS runner)."
)
REAL_NOTE_ANDROID = (
    "The Android emulator is connected in Direct mode "
    "to a TailRemote v2.1.0 host (a GitHub Actions Windows runner)."
)
REAL_NOTE_BOTH = (
    "Both remote desktops are live sessions with TailRemote v2.1.0 hosts on GitHub Actions runners, in Direct mode: "
    "the iOS simulator with a macOS host, the Android emulator with a Windows host."
)
# 連上真主機的那一張圖，兩個平台各一份
REAL_SETS = {
    "ios": {
        "out": "real-session.png",
        "phones": [
            ("real-ios-session.png", "Once connected", "The remote desktop, seen on the phone"),
            ("real-ios-typed.png", "Typing from the phone", "The text appears in the host's document"),
            ("real-ios-touch.png", "Touch reaches the host", "The test's monitor window counts moves, clicks and scrolls"),
        ],
        "hosts": [("real-host-mac.png", "The host's own screen", "Captured on the host after the text was typed")],
        "title": "Connected to a real host · iOS",
        "subtitle": "TailDesk in the iOS simulator, connected in Direct mode to TailRemote v2.1.0 on macOS",
        "source": "The host is a GitHub Actions macOS runner; the document and the event monitor on its desktop were opened by the test.",
    },
    "android": {
        "out": "real-session-android.png",
        "phones": [
            ("real-android-session.png", "Once connected", "The remote Windows desktop, seen on the phone"),
            ("real-android-typed.png", "Typing from the phone", "The text appears in the host's Notepad"),
            ("real-android-start.png", "A tap is a click", "Tapping with the cursor on Start opens the Start menu"),
        ],
        "hosts": [("real-host-win.png", "The host's own screen", "Captured on the host after the text was sent")],
        "title": "Connected to a real host · Android",
        "subtitle": "TailDesk in the Android emulator, connected in Direct mode to TailRemote v2.1.0 on Windows",
        "source": (
            "The host is a GitHub Actions Windows runner and the emulator runs on a second, Linux runner; "
            "the test joins the two with its own WireGuard tunnel."
        ),
    },
}
# 「模擬器」在英文裡 Android 叫 emulator、iOS 叫 simulator
VIRTUAL_DEVICE = {"android": "emulator", "ios": "simulator"}


@lru_cache(maxsize=None)
def faces() -> tuple[tuple[str, str] | None, tuple[str, str] | None]:
    """找到的字型檔：(拉丁, 中文)，各是 (一般體, 粗體)；沒有的那一邊是 None。"""

    def pick(candidates: list[tuple[str, str]]) -> tuple[str, str] | None:
        for regular, bold in candidates:
            if Path(regular).is_file() and Path(bold).is_file():
                return regular, bold
        return None

    return pick(LATIN_FONTS), pick(CJK_FONTS)


@lru_cache(maxsize=None)
def load_font(path: str, pixels: int, index: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(path, pixels, index=index)


def font(size: int, bold: bool = False, cjk: bool = False) -> ImageFont.FreeTypeFont:
    """cjk=True 要中文字型；沒有中文字型，或沒要中文，就給拉丁字型。"""
    latin, han = faces()
    if han is not None and (cjk or latin is None):
        return load_font(han[1 if bold else 0], size * SS, TC_INDEX)
    if latin is not None:
        return load_font(latin[1 if bold else 0], size * SS, 0)
    return ImageFont.load_default(size * SS)  # 什麼都沒裝：Pillow 10.1 起內建的向量字型


def demo_note() -> str:
    """示範模式的說明。截圖是英文介面，標籤就照英文介面的字寫。"""
    tag = f'"{DEMO_TAG_EN}"'
    return f"Screens tagged {tag} in the corner are the app's built-in demo mode, not connected to a host."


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


def runs(value: str) -> list[tuple[bool, str]]:
    """把一行字切成 (是不是中日韓字, 那一段) ；兩種字型都有的時候才需要切。"""
    latin, han = faces()
    if latin is None or han is None:
        return [(False, value)]
    out: list[tuple[bool, str]] = []
    for ch in value:
        wide = ord(ch) >= 0x2E80
        if out and out[-1][0] == wide:
            out[-1] = (wide, out[-1][1] + ch)
        else:
            out.append((wide, ch))
    return out


def text(d: ImageDraw.ImageDraw, xy: tuple[float, float], value: str, size: int, color, bold=False, anchor="la") -> None:
    parts = runs(value)
    if len(parts) == 1 and not parts[0][0]:
        d.text((s(xy[0]), s(xy[1])), value, font=font(size, bold), fill=color, anchor=anchor)
        return
    # 中英混排：一段一段畫，全部對齊拉丁字型的基線
    ascent, descent = font(size, bold).getmetrics()
    x, y = float(s(xy[0])), float(s(xy[1]))
    total = sum(font(size, bold, wide).getlength(part) for wide, part in parts)
    if anchor[0] == "m":
        x -= total / 2
    elif anchor[0] == "r":
        x -= total
    if anchor[1] == "a":
        y += ascent
    elif anchor[1] == "m":
        y += (ascent - descent) / 2
    for wide, part in parts:
        face = font(size, bold, wide)
        d.text((x, y), part, font=face, fill=color, anchor="ls")
        x += face.getlength(part)


def text_width(value: str, size: int, bold=False) -> float:
    return sum(font(size, bold, wide).getlength(part) for wide, part in runs(value)) / SS


def line_height(size: int) -> int:
    return int(round(size * 1.36))


def wrap(value: str, size: int, max_width: float, bold=False, balance=False) -> list[str]:
    """照寬度在空白的地方換行。balance=True 會在行數不變的前提下把每行收到差不多長（置中的說明用）。"""

    def greedy(limit: float) -> list[str]:
        lines: list[str] = []
        line = ""
        for word in value.split(" "):
            trial = f"{line} {word}" if line else word
            if line and text_width(trial, size, bold) > limit:
                lines.append(line)
                line = word
            else:
                line = trial
        return lines + [line]

    lines = greedy(max_width)
    if balance and len(lines) > 1:
        limit = max_width
        while limit > 8:
            limit -= 8
            trial = greedy(limit)
            if len(trial) > len(lines) or max(text_width(item, size, bold) for item in trial) > max_width:
                break
            lines = trial
    return lines


def fit_size(values: list[str], size: int, max_width: float, bold=False, min_size: int = 12) -> int:
    """這幾行字都放得進 max_width 的最大字級（不超過 size，不小於 min_size）。"""
    while size > min_size and any(text_width(value, size, bold) > max_width for value in values):
        size -= 1
    return size


def paragraph(
    d: ImageDraw.ImageDraw,
    xy: tuple[float, float],
    value: str,
    size: int,
    color,
    max_width: float,
    bold=False,
    anchor="la",
    min_size: int | None = None,
    balance=False,
) -> float:
    """畫一段字：太寬先縮字（最小到 min_size），還是太寬就換行。回傳這段字底下的 y。"""
    size = fit_size([value], size, max_width, bold, min_size or size)
    step = line_height(size)
    lines = wrap(value, size, max_width, bold, balance)
    for i, line in enumerate(lines):
        text(d, (xy[0], xy[1] + i * step), line, size, color, bold, anchor)
    return xy[1] + len(lines) * step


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


def note_lines(sentences: list[str], size: int, max_width: float) -> list[str]:
    """來源說明要排成哪幾行：一行放得下就一行，放不下就一句一行（一句還是太長才在句子裡換行）。"""
    sentences = [sentence for sentence in sentences if sentence]
    joined = " ".join(sentences)
    if text_width(joined, size) <= max_width:
        return [joined]
    return [line for sentence in sentences for line in wrap(sentence, size, max_width, balance=True)]


def footnote_extra(sentences: list[str], max_width: float, size: int = 22) -> int:
    """來源說明超過一行時，比一行多出來的高度。"""
    return (len(note_lines(sentences, size, max_width)) - 1) * line_height(size)


def footnote(d: ImageDraw.ImageDraw, x: float, y: float, sentences: list[str], max_width: float, size: int = 22) -> None:
    """整張圖唯一的來源說明。y 是最後一行的位置，放不下一行就往上多排幾行。"""
    lines = note_lines(sentences, size, max_width)
    step = line_height(size)
    for i, line in enumerate(lines):
        text(d, (x, y - (len(lines) - 1 - i) * step), line, size, TEXT_3)


# ---------------------------------------------------------------------------


def make_hero(raw: Path, out: Path) -> None:
    width, height = 2400, 1260
    canvas = backdrop(width, height)
    d = ImageDraw.Draw(canvas)

    # 左欄的字不能壓到右邊的手機（x=1040 起）：太寬先縮字，再不行就換行，下面的跟著往下排
    left, column = 136.0, 1040 - 136 - 50
    text(d, (130, 246), "TailDesk", 150, TEXT, bold=True)
    y = paragraph(d, (left, 450), "Mobile client for TailRemote hosts", 54, TEXT, column, min_size=46)
    y = paragraph(d, (left, y + 9), "Native Android and iOS apps sharing one Rust core", 36, TEXT_2, column, min_size=31)

    x, y = left, y + 59
    for label, color in (("Android", SUCCESS), ("iOS", ACCENT), ("Rust core", WARNING), ("AGPL-3.0-only", TEXT_2)):
        if x > left and x + text_width(label, 26, True) + 36 > left + column:
            x, y = left, y + 64
        x += pill(d, x, y, label, 26, color) + 16

    land = first(raw, "real-ios-landscape.png")
    # 直放的那支優先用 Android 連 Windows 主機的真畫面，兩個平台就都出現在同一張圖上
    droid = first(raw, "real-android-typed.png", "real-android-session.png")
    port = droid if droid is not None else first(raw, "real-ios-typed.png", "real-ios-session.png")
    host = first(raw, "real-host-mac.png")
    real = land is not None or port is not None
    if land is not None and land.width > land.height:
        w, h = paste_device(canvas, land, 1040, 150, 540)
        text(d, (1040 + w / 2, 150 + h + 18), "iPhone, landscape · remote Mac desktop", 22, TEXT_3, anchor="ma")
    if host is not None:
        w, h = paste_device(canvas, host, 1040, 790, 330, screen=True)
        # 說明夾在主機螢幕和右邊直放的手機（x=1960 起）中間
        beside = 1960 - 34 - (1040 + w + 26)
        y = paragraph(d, (1040 + w + 26, 790 + 120), "The host's own screen", 26, TEXT_2, beside)
        note = "Text typed on the iPhone appears in this document"
        paragraph(d, (1040 + w + 26, y + 7), note, 22, TEXT_3, beside, balance=True)
    if port is not None:
        w, h = paste_device(canvas, port, 1960, 300, 860)
        label = "Android · remote Windows desktop" if droid is not None else "iPhone, portrait"
        text(d, (1960 + w / 2, 300 + h + 18), label, 22, TEXT_3, anchor="ma")
    if not real:
        # 沒有真連線的圖就退回示範模式的畫面，而且照實寫
        shots = [
            (load(raw, "android-connect.png"), 1090, 190, 880, "Android · Connect screen"),
            (load(raw, "ios-keys.png"), 1560, 110, 1010, "iOS · Special key row"),
        ]
        for shot, sx, sy, sh, label in shots:
            if shot is None:
                continue
            w, h = paste_device(canvas, shot, sx, sy, sh)
            text(d, (sx + w / 2, sy + h + 22), label, 22, TEXT_3, anchor="ma")
    # 來源說明留在直放手機的左邊，不去碰它底下的字
    if not real:
        source = [demo_note()]
    elif droid is not None and land is not None:
        source = [REAL_NOTE_BOTH]
    elif droid is not None:
        source = ["The remote desktop is a live session. " + REAL_NOTE_ANDROID]
    else:
        source = [REAL_NOTE_IOS]
    footnote(d, left, height - 70, source, 1960 - 60 - left)
    finish(canvas, out / "hero.png")


def make_real(raw: Path, out: Path, platform: str) -> None:
    """連上真主機的那幾張：手機畫面和主機自己的螢幕並排。一個平台一張圖。"""
    spec = REAL_SETS[platform]
    phones = [(first(raw, name), label, note) for name, label, note in spec["phones"]]
    phones = [item for item in phones if item[0] is not None]
    hosts = [(first(raw, name), label, note) for name, label, note in spec["hosts"]]
    host, host_label, host_note = next((item for item in hosts if item[0] is not None), (None, "", ""))
    if not phones:
        return
    cell_h, margin, gap, top = 820, 110, 70, 250
    widths = [device_width(shot, cell_h) for shot, _, _ in phones]
    host_h = 600
    host_w = device_width(host, host_h) if host is not None else 0
    width = int(margin * 2 + sum(widths) + gap * (len(phones) - 1) + (host_w + gap + 30 if host is not None else 0))
    source = ["Real screenshots; only the frames and captions were added.", spec["source"]]
    # 每支手機底下的字不超過自己那一格；標題一起縮，小字放不下就換行，圖跟著加高
    caption_w = min(widths) + gap - 30
    label_size = fit_size([label for _, label, _ in phones], 30, caption_w, True, 22)
    note_rows = max(len(wrap(note, 21, caption_w, balance=True)) for _, _, note in phones)
    height = int(top + cell_h + 230 + (note_rows - 1) * line_height(21) + footnote_extra(source, width - margin * 2))
    canvas = backdrop(width, height)
    d = ImageDraw.Draw(canvas)
    text(d, (margin, 70), spec["title"], 60, TEXT, bold=True)
    subtitle = spec["subtitle"]
    text(d, (margin, 160), subtitle, fit_size([subtitle], 26, width - margin * 2, min_size=18), TEXT_2)
    x = float(margin)
    for (shot, label, note), w in zip(phones, widths):
        fw, fh = paste_device(canvas, shot, x, top, cell_h)
        text(d, (x + fw / 2, top + fh + 20), label, label_size, TEXT, bold=True, anchor="ma")
        paragraph(d, (x + fw / 2, top + fh + 64), note, 21, TEXT_3, caption_w, anchor="ma", balance=True)
        x += w + gap
    if host is not None:
        x += 30
        y = top + (cell_h - host_h) / 2
        fw, fh = paste_device(canvas, host, x, y, host_h, screen=True)
        text(d, (x + fw / 2, y + fh + 20), host_label, 30, TEXT, bold=True, anchor="ma")
        paragraph(d, (x + fw / 2, y + fh + 64), host_note, 21, TEXT_3, fw, anchor="ma", balance=True)
    footnote(d, margin, height - 64, source, width - margin * 2)
    finish(canvas, out / spec["out"])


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
    note = [
        f"Real screenshots from the {VIRTUAL_DEVICE[platform]}; only the frames and captions were added.",
        demo_note(),
    ]
    height = int(top + rows * (cell_h + row_gap) + 90 + footnote_extra(note, width - margin * 2))
    canvas = backdrop(width, height)
    d = ImageDraw.Draw(canvas)

    text(d, (margin, 70), title, 60, TEXT, bold=True)
    text(d, (margin, 160), source, fit_size([source], 26, width - margin * 2, min_size=18), TEXT_2)
    # 每格的名稱用同一個字級，最長的那個也不能超出自己那一欄
    label_size = fit_size([label for _, label, _ in shots], 30, cell_w + gap_x - 30, True, 20)

    for i, (state, label, shot) in enumerate(shots):
        col, row = i % columns, i // columns
        w = device_width(shot, cell_h)
        x = margin + col * (cell_w + gap_x) + (cell_w - w) / 2
        y = top + row * (cell_h + row_gap)
        fw, fh = paste_device(canvas, shot, x, y, cell_h)
        cx = x + fw / 2
        text(d, (cx, y + fh + 20), label, label_size, TEXT, bold=True, anchor="ma")
    footnote(d, margin, height - 64, note, width - margin * 2)
    finish(canvas, out / f"{platform}-screens.png")


def make_landscape(raw: Path, out: Path) -> None:
    # (截圖, 說明, 是不是連上真主機, 哪一種模擬器)
    shots = [
        (first(raw, "real-ios-landscape.png"), "iPhone · remote Mac desktop", True, "simulator"),
        (first(raw, "real-android-landscape.png"), "Android · remote Windows desktop", True, "emulator"),
        (load(raw, "android-land-session.png"), "Android · Remote screen", False, "emulator"),
        (load(raw, "android-land-keys.png"), "Android · Special key row", False, "emulator"),
    ]
    # 只收真的橫向（寬大於高）的截圖，模擬器沒轉成功的不拿來充數
    shots = [item for item in shots if item[0] is not None and item[0].width > item[0].height][:2]
    if not shots:
        return
    cell_h, margin, gap = 470, 110, 80
    widths = [device_width(shot, cell_h) for shot, _, _, _ in shots]
    width = int(margin * 2 + sum(widths) + gap * (len(shots) - 1))
    real_count = sum(1 for _, _, real, _ in shots if real)
    has_demo = any(not real for _, _, real, _ in shots)
    devices = " and ".join(dict.fromkeys(device for _, _, _, device in shots))
    if real_count == len(shots):
        live = "Both were captured while connected to a real host." if real_count > 1 else "Captured while connected to a real host."
    elif real_count:
        live = "The Mac desktop one was captured while connected to a real host."
    else:
        live = ""
    note = [f"Real screenshots from the {devices}.", live, demo_note() if has_demo else ""]
    height = 250 + cell_h + 170 + footnote_extra(note, width - margin * 2)
    canvas = backdrop(width, height)
    d = ImageDraw.Draw(canvas)
    text(d, (margin, 70), "Landscape", 60, TEXT, bold=True)
    subtitle = "Turn the phone sideways and the remote screen gets bigger"
    text(d, (margin, 160), subtitle, fit_size([subtitle], 26, width - margin * 2, min_size=18), TEXT_2)
    label_size = fit_size([label for _, label, _, _ in shots], 30, min(widths) + gap - 30, True, 20)
    x = float(margin)
    for (shot, label, _, _), w in zip(shots, widths):
        fw, fh = paste_device(canvas, shot, x, 250, cell_h)
        text(d, (x + fw / 2, 250 + fh + 20), label, label_size, TEXT, bold=True, anchor="ma")
        x += w + gap
    footnote(d, margin, height - 60, note, width - margin * 2)
    finish(canvas, out / "landscape.png")


def make_tour(raw: Path, out: Path) -> None:
    """Android 和 iOS 並排、一個狀態一格的輪播。每一格都是靜止的截圖，不是錄影。"""
    global SS
    saved, SS = SS, 1
    try:
        width, device_h = 1080, 760
        note = note_lines(["A slideshow of still screenshots, not a recording.", demo_note()], 18, width - 80)
        height = 1010 + (len(note) - 1) * line_height(18)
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
            pair = [(a, "Android emulator"), (i, "iOS simulator")]
            pair = [item for item in pair if item[0] is not None]
            total = sum(device_width(shot, device_h) for shot, _ in pair) + 90 * (len(pair) - 1)
            x = (width - total) / 2
            for shot, name in pair:
                fw, fh = paste_device(canvas, shot, x, 120, device_h)
                text(d, (x + fw / 2, 120 + fh + 14), name, 20, TEXT_2, anchor="ma")
                x += device_width(shot, device_h) + 90
            for row, line in enumerate(note):
                y = height - 44 - (len(note) - 1 - row) * line_height(18)
                text(d, (width / 2, y), line, 18, TEXT_3, anchor="ma")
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
    latin, han = faces()
    print(f"fonts  latin: {Path(latin[0]).name if latin else '-'}  cjk: {Path(han[0]).name if han else '-'}")
    make_hero(raw, out)
    make_real(raw, out, "ios")
    make_real(raw, out, "android")
    make_grid(raw, out, "android", "Android", "Android 14 emulator (API 34, x86_64), captured on GitHub Actions")
    make_grid(raw, out, "ios", "iOS", "iPhone simulator, captured on a GitHub Actions macOS runner")
    make_landscape(raw, out)
    make_tour(raw, out)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
