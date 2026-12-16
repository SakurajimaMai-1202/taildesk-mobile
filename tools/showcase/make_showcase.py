#!/usr/bin/env python3
"""產生 docs/showcase/ 裡的所有圖片。

用法（在版本庫的任何位置都可以跑）：

    python3 tools/showcase/make_showcase.py                  # 全部重畫
    python3 tools/showcase/make_showcase.py --only terminal  # 只畫兩張終端機 PNG
    python3 tools/showcase/make_showcase.py --only replay    # 只畫 terminal-replay.gif
    python3 tools/showcase/make_showcase.py --only mockup    # 只畫 ui-mockup.gif 和 ui-mockup-still.png
    python3 tools/showcase/make_showcase.py --write-summary  # 從 terminal-tests.txt 重新產生摘要檔

輸入只有 docs/showcase/ 裡的三個文字檔（真實指令輸出）和這個檔案裡的繪圖程式。
不連網路、不讀時鐘、不用亂數，同樣的輸入會畫出同樣的圖。

兩類圖要分清楚：

- terminal-*.png、terminal-replay.gif：文字逐字來自真實的指令輸出。
  重播動畫的節奏是後製的，圖裡有標明。
- ui-mockup.gif、ui-mockup-still.png：手繪的示意圖。App 沒有建置過也沒有跑過，
  所以這不是螢幕截圖；每一格最上面都有「示意圖，不是實際 App 畫面」的橫幅，不要拿掉。
  畫面的排版和文字照 android/app/src/main/res 裡的 layout 和 strings，
  遠端桌面是虛構的（只有方塊和線條）。

需要 Python 3 和 Pillow，字型用 DejaVu 和文泉驛正黑（路徑見下面）。
"""

from __future__ import annotations

import argparse
import re
import sys
import unicodedata
from functools import lru_cache
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "docs" / "showcase"

# 擷取輸出當下的資訊。重新擷取文字檔之後要一起改（commit 用 `git rev-parse --short HEAD`）。
CAPTURE_PLATFORM = "Linux x86_64"
CAPTURE_DATE = "2026-12-16"
CAPTURE_COMMIT = "e1e8f53"

FOOTER_REAL = f"真實指令輸出（{CAPTURE_PLATFORM}，{CAPTURE_DATE}，commit {CAPTURE_COMMIT}）"
LABEL_REPLAY = "重播：真實的測試輸出，節奏是後製的"
BANNER_MOCKUP = "示意圖，不是實際 App 畫面"

FONT_SANS = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
FONT_MONO = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"
FONT_CJK = "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc"
CJK_INDEX_SANS = 0  # WenQuanYi Zen Hei
CJK_INDEX_MONO = 1  # WenQuanYi Zen Hei Mono


# ---------------------------------------------------------------------------
# 字型和文字
# ---------------------------------------------------------------------------


@lru_cache(maxsize=None)
def font(path: str, size: int, index: int = 0) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(path, size, index=index)


def is_cjk(ch: str) -> bool:
    """這個字要不要用中文字型畫。DejaVu 沒有中日韓字形，畫出來會是方框。"""
    return ord(ch) >= 0x2E80 or ch == "…"


@lru_cache(maxsize=None)
def _notdef(path: str, index: int) -> bytes:
    # 字型裡沒有的字會畫成同一個「缺字」字形，拿一個一定沒有的碼位來比
    return bytes(font(path, 24, index).getmask("\U0010fffe"))


@lru_cache(maxsize=None)
def has_glyph(path: str, index: int, ch: str) -> bool:
    if ch.isspace():
        return True
    return bytes(font(path, 24, index).getmask(ch)) != _notdef(path, index)


def check_glyphs(text: str, mono: bool) -> None:
    """有任何一個字畫不出來就停下來，不要產生帶方框的圖。"""
    for ch in text:
        if ch == "\n":
            continue
        if mono:
            wide = unicodedata.east_asian_width(ch) in "WF"
            path, index = (FONT_CJK, CJK_INDEX_MONO) if wide else (FONT_MONO, 0)
        else:
            path, index = (FONT_CJK, CJK_INDEX_SANS) if is_cjk(ch) else (FONT_SANS, 0)
        if not has_glyph(path, index, ch):
            raise SystemExit(f"字型裡沒有這個字：{ch!r}（U+{ord(ch):04X}）")


def split_runs(text: str):
    """把一行切成「中文」和「非中文」交替的小段。"""
    runs: list[tuple[bool, str]] = []
    for ch in text:
        kind = is_cjk(ch)
        if runs and runs[-1][0] == kind:
            runs[-1] = (kind, runs[-1][1] + ch)
        else:
            runs.append((kind, ch))
    return runs


def run_font(kind: bool, size: int) -> ImageFont.FreeTypeFont:
    return font(FONT_CJK, size, CJK_INDEX_SANS) if kind else font(FONT_SANS, size)


def text_width(text: str, size: float, scale: int = 1) -> float:
    px = round(size * scale)
    return sum(run_font(kind, px).getlength(run) for kind, run in split_runs(text)) / scale


class Cv:
    """放大 scale 倍畫、最後縮回來的畫布。座標和字級都用成品的像素寫。

    Pillow 畫圓角和圓形沒有反鋸齒，放大再縮小才會平滑。
    """

    def __init__(self, w: int, h: int, bg, scale: int = 2):
        self.w, self.h, self.s = w, h, scale
        self.im = Image.new("RGB", (w * scale, h * scale), bg)
        self.d = ImageDraw.Draw(self.im, "RGBA")

    def _box(self, box):
        s = self.s
        return [round(box[0] * s), round(box[1] * s), round(box[2] * s) - 1, round(box[3] * s) - 1]

    def rect(self, box, fill=None, outline=None, width: float = 1, r: float = 0):
        b = self._box(box)
        if b[2] < b[0] or b[3] < b[1]:
            return
        w = max(1, round(width * self.s))
        if r > 0:
            self.d.rounded_rectangle(b, radius=r * self.s, fill=fill, outline=outline, width=w)
        else:
            self.d.rectangle(b, fill=fill, outline=outline, width=w)

    def circle(self, cx, cy, r, fill=None, outline=None, width: float = 1):
        s = self.s
        b = [round((cx - r) * s), round((cy - r) * s), round((cx + r) * s), round((cy + r) * s)]
        self.d.ellipse(b, fill=fill, outline=outline, width=max(1, round(width * s)))

    def line(self, x0, y0, x1, y1, fill, width: float = 1):
        s = self.s
        self.d.line([x0 * s, y0 * s, x1 * s, y1 * s], fill=fill, width=max(1, round(width * s)))

    def text(self, x, y, text, size, fill, stroke: float = 0, anchor: str = "l"):
        """y 是基線。anchor：l 靠左、m 置中、r 靠右。中文和英數各用自己的字型，基線對齊。

        stroke 是描邊的寬度（成品的像素）。文泉驛沒有粗體，要加粗只能描邊；
        筆畫多的字描太粗會糊成一團，0.5 是上限。
        """
        s = self.s
        px = round(size * s)
        width = sum(run_font(kind, px).getlength(run) for kind, run in split_runs(text))
        cx = x * s
        if anchor == "m":
            cx -= width / 2
        elif anchor == "r":
            cx -= width
        sw = round(stroke * s)
        for kind, run in split_runs(text):
            f = run_font(kind, px)
            self.d.text((cx, y * s), run, font=f, fill=fill, anchor="ls", stroke_width=sw, stroke_fill=fill)
            cx += f.getlength(run)

    def paste(self, other: "Cv | Image.Image", x, y, mask: Image.Image | None = None):
        im = other.im if isinstance(other, Cv) else other
        self.im.paste(im, (round(x * self.s), round(y * self.s)), mask)

    def finish(self) -> Image.Image:
        if self.s == 1:
            return self.im
        return self.im.resize((self.w, self.h), Image.LANCZOS)


# ---------------------------------------------------------------------------
# 文字檔
# ---------------------------------------------------------------------------


def read_lines(name: str) -> list[str]:
    text = (OUT / name).read_text(encoding="utf-8")
    if "\x1b" in text or "\t" in text or "\r" in text:
        raise SystemExit(f"{name} 裡有控制字元，先處理掉再畫")
    return text.rstrip("\n").split("\n")


def build_summary(full_lines: list[str]) -> list[str]:
    """從完整的測試輸出挑出摘要：指令那一行、每個測試執行檔的標題行、每一行 test result，順序不變、字不改。

    標題行除了「Running …」也包含「Doc-tests …」，不然最後幾行 test result 會不知道是誰的。
    最後加一行合計，那一行是這裡算的，不是 cargo 印的，所以用「# 合計：」開頭。
    """
    kept: list[str] = []
    passed = failed = results = 0
    for line in full_lines:
        if line.startswith("$ "):
            kept.append(line)
        elif re.match(r"^\s+(Running|Doc-tests) ", line):
            kept.append(line)
        elif line.startswith("test result:"):
            m = re.search(r"(\d+) passed; (\d+) failed", line)
            if not m:
                raise SystemExit(f"讀不懂這一行 test result：{line}")
            passed += int(m.group(1))
            failed += int(m.group(2))
            results += 1
            kept.append(line)
    kept.append(f"# 合計：{passed} passed; {failed} failed（上面 {results} 行 test result 的加總，不是 cargo 的輸出）")
    return kept


def load_summary(write: bool) -> list[str]:
    expected = build_summary(read_lines("terminal-tests.txt"))
    path = OUT / "terminal-tests-summary.txt"
    if write:
        path.write_text("\n".join(expected) + "\n", encoding="utf-8")
    actual = read_lines("terminal-tests-summary.txt")
    if actual != expected:
        raise SystemExit(
            "terminal-tests-summary.txt 和 terminal-tests.txt 對不上，"
            "用 --write-summary 重新產生，或檢查是誰改了檔案"
        )
    return actual


# ---------------------------------------------------------------------------
# 終端機視窗
# ---------------------------------------------------------------------------

TERM_BG = (22, 24, 29)
TERM_WINDOW = (13, 15, 19)
TERM_BAR = (27, 30, 37)
TERM_BORDER = (43, 47, 56)
TERM_DOT = (74, 79, 90)
TERM_TEXT = (201, 206, 214)
TERM_PROMPT = (240, 243, 247)
TERM_NOTE = (242, 193, 78)  # 「#」開頭的行：不是程式印的，是擷取時加的註記
TERM_DIM = (139, 147, 161)


class Terminal:
    """一個深色的終端機視窗。文字用等寬格子排：英數一格，全形字兩格。"""

    def __init__(self, width: int, size: int, rows: int, margin: int, footer_rows: int = 1):
        self.width, self.size, self.rows = width, size, rows
        self.margin = margin
        self.pad = round(size * 1.4)
        self.bar_h = round(size * 2.2)
        self.lh = round(size * 1.5)
        self.cell = font(FONT_MONO, size).getlength("M")
        self.x0 = margin + self.pad
        self.y0 = margin + self.bar_h + round(size * 0.9)
        self.text_bottom = self.y0 + rows * self.lh
        self.rule_y = self.text_bottom + round(size * 0.5)
        self.footer_h = round(size * 2.3) * footer_rows
        self.height = self.rule_y + self.footer_h + margin
        self.usable = width - 2 * self.x0

    def cells(self, line: str) -> int:
        return sum(2 if unicodedata.east_asian_width(ch) in "WF" else 1 for ch in line)

    def check_fits(self, lines: list[str]) -> None:
        for line in lines:
            if self.cells(line) * self.cell > self.usable:
                raise SystemExit(f"這一行比視窗寬，會被切掉：{line}")
            check_glyphs(line, mono=True)

    def chrome(self) -> Image.Image:
        """視窗的外框、標題列和頁尾的分隔線（沒有文字）。"""
        m = self.margin
        cv = Cv(self.width, self.height, TERM_BG, scale=3)
        box = (m, m, self.width - m, self.height - m)
        cv.rect(box, fill=TERM_BAR, outline=TERM_BORDER, width=1, r=12)
        # 標題列以下換成視窗底色，下緣的圓角留著
        cv.rect((m + 1, m + self.bar_h, self.width - m - 1, self.height - m - 13), fill=TERM_WINDOW)
        cv.rect((m + 1, self.height - m - 40, self.width - m - 1, self.height - m - 1), fill=TERM_WINDOW, r=11)
        for i in range(3):
            cv.circle(m + self.pad + i * 20, m + self.bar_h / 2, 6, fill=TERM_DOT)
        cv.line(m + 1, self.rule_y, self.width - m - 1, self.rule_y, fill=TERM_BORDER, width=1)
        return cv.finish()

    def draw_line(self, d: ImageDraw.ImageDraw, row: int, line: str, cursor: bool = False) -> None:
        if line.startswith("$ "):
            color = TERM_PROMPT
        elif line.startswith("#"):
            color = TERM_NOTE
        else:
            color = TERM_TEXT
        base = self.y0 + row * self.lh + self.size
        mono = font(FONT_MONO, self.size)
        cjk = font(FONT_CJK, self.size, CJK_INDEX_MONO)
        col = 0
        run = ""
        run_col = 0
        for ch in line:
            if unicodedata.east_asian_width(ch) in "WF":
                if run:
                    d.text((self.x0 + run_col * self.cell, base), run, font=mono, fill=color, anchor="ls")
                    run = ""
                # 全形字放在兩格的正中間
                cx = self.x0 + (col + 1) * self.cell
                d.text((cx, base), ch, font=cjk, fill=color, anchor="ms")
                col += 2
            else:
                if not run:
                    run_col = col
                run += ch
                col += 1
        if run:
            d.text((self.x0 + run_col * self.cell, base), run, font=mono, fill=color, anchor="ls")
        if cursor:
            x = self.x0 + col * self.cell
            d.rectangle([x, base - self.size + 2, x + self.cell - 1, base + 3], fill=TERM_TEXT)

    def footer(self, d: ImageDraw.ImageDraw, left: str, left_color, right: str = "") -> None:
        check_glyphs(left + right, mono=False)
        size = self.size - 1 if self.size >= 16 else self.size + 1
        base = self.rule_y + round(self.footer_h * 0.63)
        x = float(self.x0)
        for kind, run in split_runs(left):
            f = run_font(kind, size)
            d.text((x, base), run, font=f, fill=left_color, anchor="ls")
            x += f.getlength(run)
        if right:
            small = size - 3
            x = self.width - self.x0 - sum(run_font(k, small).getlength(r) for k, r in split_runs(right))
            for kind, run in split_runs(right):
                f = run_font(kind, small)
                d.text((x, base), run, font=f, fill=TERM_DIM, anchor="ls")
                x += f.getlength(run)


def make_terminal_png(source: str, target: str, lines: list[str] | None = None) -> None:
    lines = lines if lines is not None else read_lines(source)
    term = Terminal(width=1200, size=17, rows=len(lines), margin=14)
    term.check_fits(lines)
    im = term.chrome()
    d = ImageDraw.Draw(im)
    for row, line in enumerate(lines):
        term.draw_line(d, row, line)
    term.footer(d, FOOTER_REAL, TERM_DIM)
    im.save(OUT / target, optimize=True)
    print(f"{target}: {im.width}x{im.height}，{len(lines)} 行，來源 {source}")


def shared_palette(samples: list[Image.Image], colors: int = 255) -> Image.Image:
    """整支動畫共用一個調色盤，每一格只存跟上一格不同的地方，檔案才會小。

    留一個色號給 Pillow 當透明色用。

    挑法分兩步，都是固定的順序，沒有亂數：
    1. 面積最大的 96 個顏色原樣放進去（底色、按鈕、文字的主要顏色）。
    2. 剩下的名額每次挑「離調色盤裡所有顏色最遠」的那個顏色。
       照面積分（median cut）的話，面積小但很鮮豔的色塊（圖表的紅色、橘色）會被併到別的顏色去；
       照距離分，每個顏色都找得到夠近的色號。
    """
    counts: dict[tuple[int, int, int], int] = {}
    for im in samples:
        for n, color in im.getcolors(maxcolors=im.width * im.height):
            counts[color] = counts.get(color, 0) + n
    ordered = sorted(counts, key=lambda c: (-counts[c], c))
    chosen = ordered[: min(96, colors)]
    rest = ordered[len(chosen):]
    far = float("inf")
    dist = [far] * len(rest)

    def update(picked: tuple[int, int, int]) -> None:
        pr, pg, pb = picked
        for i, (r, g, b) in enumerate(rest):
            d = (r - pr) ** 2 + (g - pg) ** 2 + (b - pb) ** 2
            if d < dist[i]:
                dist[i] = d

    for color in chosen:
        update(color)
    while len(chosen) < colors and rest:
        best = max(range(len(rest)), key=dist.__getitem__)
        if dist[best] == 0:
            break
        chosen.append(rest[best])
        update(rest[best])

    palette = [v for color in chosen for v in color]
    palette += [0] * (768 - len(palette))
    pal = Image.new("P", (1, 1))
    pal.putpalette(palette)
    return pal


def save_gif(target: str, frames: list[Image.Image], durations: list[int], samples: list[Image.Image]) -> None:
    pal = shared_palette(samples)
    out = [im.quantize(palette=pal, dither=Image.Dither.NONE) for im in frames]
    out[0].save(
        OUT / target,
        save_all=True,
        append_images=out[1:],
        duration=durations,
        loop=0,
        optimize=False,
        disposal=1,
    )
    # 連續兩格完全一樣時 Pillow 會併成一格、時間相加，所以格數和時間要從寫好的檔案讀回來
    with Image.open(OUT / target) as written:
        stored = []
        for i in range(written.n_frames):
            written.seek(i)
            stored.append(written.info["duration"])
    print(
        f"{target}: {frames[0].width}x{frames[0].height}，畫了 {len(frames)} 格，"
        f"檔案裡 {len(stored)} 格，{sum(stored) / 1000:.2f} 秒"
    )


def make_replay_gif(summary: list[str]) -> None:
    """把摘要檔照順序一行一行顯示出來。內容是真的，出現的速度是這裡排的。"""
    command = summary[0]
    if not command.startswith("$ "):
        raise SystemExit("摘要檔的第一行應該是指令")
    term = Terminal(width=900, size=14, rows=len(summary), margin=10)
    term.check_fits(summary)
    base = term.chrome()
    d = ImageDraw.Draw(base)
    meta = f"{CAPTURE_PLATFORM} · {CAPTURE_DATE} · commit {CAPTURE_COMMIT}"
    term.footer(d, LABEL_REPLAY, TERM_NOTE, meta)

    frames: list[Image.Image] = []
    durations: list[int] = []

    def emit(shown: list[str], ms: int, cursor: bool = False) -> None:
        im = base.copy()
        dd = ImageDraw.Draw(im)
        for row, line in enumerate(shown):
            term.draw_line(dd, row, line, cursor=cursor and row == len(shown) - 1)
        frames.append(im)
        durations.append(ms)

    # 1. 提示字元，然後一個字一個字打出指令
    emit(["$ "], 600, cursor=True)
    for n in range(3, len(command) + 1):
        emit([command[:n]], 60, cursor=True)
    emit([command], 500, cursor=True)

    # 2. 輸出一行一行出現：標題行停久一點，結果行快一點
    for n in range(2, len(summary)):
        line = summary[n - 1]
        emit(summary[:n], 220 if line.startswith("test result:") else 380)

    # 3. 最後是合計那一行，停 3 秒
    emit(summary[:-1], 700)
    emit(summary, 3000)

    save_gif("terminal-replay.gif", frames, durations, [frames[0], frames[len(command)], frames[-1]])


# ---------------------------------------------------------------------------
# 介面示意圖
# ---------------------------------------------------------------------------

# App 的文字，照 android/app/src/main/res/values/strings.xml 抄的。
# strings.xml 改了這裡要跟著改。
S_HOST_LABEL = "主機網址"
S_TOKEN_LABEL = "Token（只有 http 的 Direct 模式需要）"
S_CONNECT = "連線"
S_DISCONNECT = "中斷"
S_KEYBOARD = "鍵盤"
S_SAS = "Ctrl+Alt+Del"
S_TEXT_HINT = "要送到主機的文字"
S_SEND = "送出"
S_KEY_ENTER = "Enter"
S_KEY_BACKSPACE = "退格"
S_STATUS_CONNECTING = "連線中…"
S_STATUS_CONNECTED = "已連線"
# status_reconnecting：「連線中斷，%1$s 秒後重新連線（第 %2$d 次）」。
# http 是 Direct 模式，第一次重連等 2000 ms（crates/tr-proto/src/reconnect.rs），秒數用一位小數。
S_STATUS_RECONNECTING = "連線中斷，2.0 秒後重新連線（第 1 次）"

SAMPLE_HOST = "http://100.64.0.2:7444"  # 範例位址
SAMPLE_TOKEN_DOTS = "•" * 10  # 密碼欄位只顯示圓點
SAMPLE_TEXT = "Hello!"

# 整張圖
MW, MH = 640, 1136
BANNER_H = 72
PHONE = (70, 92, 570, 1040)
BEZEL = 14
SW, SH = 472, 920  # 手機螢幕
STATUS_H = 30
NAV_H = 24
APP_BOTTOM = SH - NAV_H
TOOLBAR_H = 63
ROW_H = 63
KB_H = 240
PW, PH = 472, 295  # 遠端畫面（16:10），等比例縮放後置中，上下留黑邊

C_PAGE = (21, 24, 30)
C_BANNER = (255, 200, 61)
C_BANNER_TEXT = (26, 20, 0)
C_PHONE = (11, 12, 14)
C_PHONE_EDGE = (58, 63, 72)
C_APP = (18, 20, 23)
C_TEXT = (232, 234, 237)
C_SECOND = (154, 160, 166)
C_HINT = (107, 113, 120)
C_ACCENT = (138, 180, 248)
C_ON_ACCENT = (16, 32, 58)
C_KB = (26, 29, 34)
C_KEY = (45, 50, 57)
C_KEY_ALT = (35, 39, 45)
C_KEY_HIT = (92, 104, 122)

CAPTIONS = [
    "輸入主機網址和 Token，按「連線」",
    "向主機建立連線",
    "已連線，出現遠端畫面（桌面是虛構的）",
    "單指移動游標，輕點是左鍵",
    "雙指移動是捲動",
    "按「鍵盤」輸入文字，再「送出」到主機",
    "連線中斷時會自動重新連線",
]

# 時間軸（秒）。每一幕的起點：
T_CONNECTING = 1.8
T_CONNECTED = 3.0
T_MOVE = 4.0
T_SCROLL = 6.4
T_TEXT = 8.4
T_RECONNECT = 12.6
T_FADE = 14.8
T_END = 15.12
FRAME_MS = 80

# 第六幕裡的時間點
T_KB_TAP = 8.55
T_KB_UP = 8.65
T_TYPE = 9.3
TYPE_STEP = 0.22
T_SEND_TAP = 10.9
T_SENT = 10.98
T_KB_TAP2 = 11.8
T_KB_DOWN = 11.9

# 虛構文件每一行的樣子：(種類, 寬度比例)。h 是標題，p 是內文，空字串是空行
DOC_LINES = [
    ("h", 0.46), ("", 0), ("p", 0.92), ("p", 0.86), ("p", 0.95), ("p", 0.58), ("", 0),
    ("h", 0.34), ("p", 0.90), ("", 0), ("p", 0.88), ("p", 0.93), ("p", 0.71), ("", 0),
    ("h", 0.40), ("p", 0.94), ("p", 0.83), ("p", 0.90), ("p", 0.47), ("", 0),
    ("p", 0.91), ("p", 0.87), ("p", 0.62), ("", 0), ("h", 0.30), ("p", 0.90), ("p", 0.80),
]
DOC_PITCH = 16
DOC_CARET_LINE = 9  # 輕點之後游標落在這個空行，送出的文字也出現在這裡
DOC_BOX = (22, 28, 292, 272)  # 文件視窗在遠端畫面裡的位置
DOC_TITLE_H = 20
DOC_SCROLL = 48  # 雙指捲動一共捲 3 行


def clamp01(u: float) -> float:
    return 0.0 if u < 0 else 1.0 if u > 1 else u


def seg(t: float, a: float, b: float) -> float:
    return clamp01((t - a) / (b - a))


def ease(u: float) -> float:
    u = clamp01(u)
    return u * u * (3 - 2 * u)


def pulse(t: float, a: float, b: float, edge: float = 0.1) -> float:
    """a 到 b 之間是 1，兩端各用 edge 秒淡入淡出。"""
    return min(seg(t, a, a + edge), 1 - seg(t, b - edge, b))


def lerp(a: float, b: float, u: float) -> float:
    return a + (b - a) * u


def button_widths(labels: list[str], size: int, pad: int) -> list[float]:
    return [text_width(label, size) + 2 * pad for label in labels]


def toolbar_buttons(sas: bool) -> dict[str, tuple[float, float]]:
    """上方那一列右邊的按鈕，回傳每一顆的 (左, 右)。Ctrl+Alt+Del 在程式裡只有 Windows 主機才會出現。"""
    labels = ([S_SAS] if sas else []) + [S_KEYBOARD, S_DISCONNECT]
    widths = button_widths(labels, 18, 14)
    x = SW - 5 - sum(widths)
    out = {}
    for label, w in zip(labels, widths):
        out[label] = (x, x + w)
        x += w
    return out


def text_row_buttons() -> dict[str, tuple[float, float]]:
    labels = [S_SEND, S_KEY_ENTER, S_KEY_BACKSPACE]
    widths = button_widths(labels, 18, 12)
    x = SW - 5 - sum(widths)
    out = {}
    for label, w in zip(labels, widths):
        out[label] = (x, x + w)
        x += w
    return out


def wrap(text: str, size: int, max_w: float, max_lines: int = 2) -> list[str]:
    """照寬度斷行：中文可以斷在任何一個字，英數和數字整段不拆。超過行數就用刪節號收尾。"""
    tokens = re.findall(r"[⺀-￿]|[^⺀-￿\s]+|\s+", text)
    lines = [""]
    for tok in tokens:
        if text_width(lines[-1] + tok, size) <= max_w or not lines[-1]:
            lines[-1] += tok
        else:
            lines.append(tok.lstrip())
    lines = [ln.rstrip() for ln in lines]
    if len(lines) > max_lines:
        lines = lines[:max_lines]
        while lines[-1] and text_width(lines[-1] + "…", size) > max_w:
            lines[-1] = lines[-1][:-1]
        lines[-1] += "…"
    return lines


def mock_state(t: float) -> dict:
    """時間 t 的畫面狀態。所有動作都是時間的函數，沒有累積的狀態，所以任何一格都可以單獨畫。"""
    st = {
        "panel": "connect",
        "step": 0,
        "status": "",
        "sas": False,
        "desktop": 0.0,
        "cursor": (0.5, 0.5),
        "doc_active": False,
        "caret": False,
        "scroll": 0.0,
        "typed": "",
        "fingers": [],  # (x, y, 不透明度)，螢幕座標
        "ripples": [],  # (x, y, 進度 0 到 1)，螢幕座標
        "click": None,  # 遠端游標上的點擊圈，進度 0 到 1
        "kb": 0.0,
        "text_row": False,
        "input": "",
        "pressed": None,
        "key_hit": None,
    }

    def tap(x: float, y: float, at: float) -> None:
        a = pulse(t, at - 0.1, at + 0.28, 0.08)
        if a > 0:
            st["fingers"].append((x, y, a))
        if at <= t < at + 0.4:
            st["ripples"].append((x, y, (t - at) / 0.4))

    if t < T_CONNECTING:
        # 第一幕：連線畫面，按「連線」
        tap(SW / 2, 322, 1.25)
        if 1.25 <= t < 1.5:
            st["pressed"] = S_CONNECT
        return st

    st["panel"] = "session"
    if t < T_CONNECTED:
        st["step"] = 1
        st["status"] = S_STATUS_CONNECTING
        return st

    st["sas"] = True
    st["status"] = S_STATUS_CONNECTED
    st["desktop"] = ease(seg(t, T_CONNECTED, T_CONNECTED + 0.3))
    st["step"] = 2
    if t < T_MOVE:
        return st

    # 第四幕：單指移動游標，然後輕點。
    # 整個遠端畫面區域是觸控板：手指移一段，游標往同一個方向移一段（乘上加速），所以手指可以放在黑邊上。
    doc_y0 = DOC_BOX[1] + DOC_TITLE_H
    caret_y = doc_y0 + 12 + DOC_CARET_LINE * DOC_PITCH
    target = (150 / PW, caret_y / PH)
    u = ease(seg(t, 4.3, 5.4))
    st["cursor"] = (lerp(0.5, target[0], u), lerp(0.5, target[1], u))
    finger_from = (322.0, 752.0)
    gain = 1.6
    finger_to = (
        finger_from[0] + (target[0] - 0.5) * PW / gain,
        finger_from[1] + (target[1] - 0.5) * PH / gain,
    )
    st["step"] = 3
    a = pulse(t, 4.1, 5.7, 0.2)
    if a > 0:
        st["fingers"].append((lerp(finger_from[0], finger_to[0], u), lerp(finger_from[1], finger_to[1], u), a))
    tap(finger_to[0], finger_to[1], 5.95)
    if t >= 6.0:
        st["doc_active"] = True
        st["caret"] = True
    if 6.0 <= t < 6.45:
        st["click"] = (t - 6.0) / 0.45
    if t < T_SCROLL:
        return st

    # 第五幕：雙指捲動，內容跟著手指走
    st["step"] = 4
    u = ease(seg(t, 6.8, 7.9))
    st["scroll"] = DOC_SCROLL * u
    a = pulse(t, 6.5, 8.2, 0.2)
    if a > 0:
        dy = -84 * u
        st["fingers"].append((204.0, 806.0 + dy, a))
        st["fingers"].append((268.0, 782.0 + dy, a))
    if t < T_TEXT:
        return st

    # 第六幕：按「鍵盤」、打字、按「送出」、再按一次「鍵盤」收起來
    st["step"] = 5
    kb_x = sum(toolbar_buttons(True)[S_KEYBOARD]) / 2
    kb_y = STATUS_H + TOOLBAR_H / 2
    if t < T_KB_DOWN + 0.3:
        tap(kb_x, kb_y, T_KB_TAP)
        if T_KB_TAP <= t < T_KB_TAP + 0.25:
            st["pressed"] = S_KEYBOARD
    st["text_row"] = T_KB_UP <= t < T_KB_DOWN
    st["kb"] = ease(seg(t, T_KB_UP, T_KB_UP + 0.3)) * (1 - ease(seg(t, T_KB_DOWN, T_KB_DOWN + 0.3)))
    if t < T_SENT:
        n = int((t - T_TYPE) / TYPE_STEP) + 1 if t >= T_TYPE else 0
        n = min(n, len(SAMPLE_TEXT))
        st["input"] = SAMPLE_TEXT[:n]
        if 0 < n and (t - T_TYPE) - (n - 1) * TYPE_STEP < 0.15:
            st["key_hit"] = n - 1
    else:
        # 送出之後輸入框清空，文字出現在遠端的文件裡
        shown = int((t - T_SENT) / 0.05) + 1
        st["typed"] = SAMPLE_TEXT[: min(shown, len(SAMPLE_TEXT))]
    if st["text_row"]:
        send_x = sum(text_row_buttons()[S_SEND]) / 2
        send_y = APP_BOTTOM - KB_H * st["kb"] - ROW_H / 2
        tap(send_x, send_y, T_SEND_TAP)
        if T_SEND_TAP <= t < T_SEND_TAP + 0.2:
            st["pressed"] = S_SEND
    tap(kb_x, kb_y, T_KB_TAP2)
    if T_KB_TAP2 <= t < T_KB_TAP2 + 0.25:
        st["pressed"] = S_KEYBOARD
    if t < T_RECONNECT:
        return st

    # 第七幕：連線中斷，畫面停在最後一張，上面顯示重新連線的那一行字
    st["step"] = 6
    st["status"] = S_STATUS_RECONNECTING
    st["pressed"] = None
    st["fingers"] = []
    st["ripples"] = []
    st["kb"] = 0.0
    st["text_row"] = False
    return st


def draw_desktop(st: dict, scale: int) -> Image.Image:
    """虛構的遠端桌面：純色背景、三個視窗，內容都是方塊和線條。不模仿任何作業系統，沒有商標。"""
    cv = Cv(PW, PH, (42, 63, 92), scale)
    cv.circle(392, 306, 176, fill=(49, 74, 107))
    cv.circle(58, -26, 118, fill=(38, 56, 80))
    # 上面的一條列
    cv.rect((0, 0, PW, 16), fill=(17, 26, 38))
    for i in range(3):
        cv.rect((10 + i * 26, 5, 28 + i * 26, 11), fill=(91, 107, 130), r=2)
    cv.rect((PW - 54, 5, PW - 30, 11), fill=(91, 107, 130), r=2)
    cv.rect((PW - 22, 5, PW - 10, 11), fill=(126, 142, 165), r=2)

    def window(box, title: str, active: bool) -> None:
        x0, y0, x1, y1 = box
        cv.rect((x0 + 2, y0 + 3, x1 + 2, y1 + 3), fill=(0, 0, 0, 70), r=5)
        cv.rect(box, fill=(244, 246, 249), r=5)
        bar = (61, 123, 224) if active else (213, 218, 226)
        cv.rect((x0, y0, x1, y0 + DOC_TITLE_H + 4), fill=bar, r=5)
        cv.rect((x0, y0 + DOC_TITLE_H, x1, y0 + DOC_TITLE_H + 5), fill=(244, 246, 249))
        cv.text(x0 + 9, y0 + 15, title, 11, (255, 255, 255) if active else (90, 98, 112))
        dot = (255, 255, 255, 190) if active else (150, 158, 171)
        cv.circle(x1 - 12, y0 + 10, 3, fill=dot)
        cv.circle(x1 - 24, y0 + 10, 3, fill=dot)

    # 右邊兩個裝飾用的小視窗
    window((308, 44, 450, 160), "圖表", False)
    bars = [(0.42, (96, 165, 250)), (0.74, (52, 199, 148)), (0.55, (250, 176, 74)), (0.88, (96, 165, 250)), (0.36, (236, 110, 122))]
    for i, (frac, color) in enumerate(bars):
        bx = 322 + i * 24
        cv.rect((bx, 150 - 70 * frac, bx + 15, 150), fill=color, r=2)
    cv.line(318, 150.5, 440, 150.5, fill=(195, 201, 211), width=1)

    window((308, 172, 450, 262), "清單", False)
    for i, color in enumerate([(96, 165, 250), (52, 199, 148), (250, 176, 74)]):
        ry = 202 + i * 19
        cv.rect((320, ry, 331, ry + 11), fill=color, r=2)
        cv.rect((340, ry + 3, 340 + [86, 62, 74][i], ry + 8), fill=(195, 201, 211), r=2)

    # 左邊的文件視窗：可以捲動，輕點之後變成作用中，送出的文字出現在游標那一行
    x0, y0, x1, y1 = DOC_BOX
    window(DOC_BOX, "便條", st["doc_active"])
    view_w, view_h = x1 - x0 - 2, y1 - y0 - DOC_TITLE_H - 3
    doc = Cv(view_w, view_h, (244, 246, 249), scale)
    text_w = view_w - 12 - 20
    scroll = st["scroll"]
    for i, (kind, frac) in enumerate(DOC_LINES):
        ly = 12 + i * DOC_PITCH - scroll
        if ly < -10 or ly > view_h + 10:
            continue
        if kind == "h":
            doc.rect((12, ly - 4, 12 + text_w * frac, ly + 4), fill=(126, 136, 152), r=2)
        elif kind == "p":
            doc.rect((12, ly - 2.5, 12 + text_w * frac, ly + 2.5), fill=(198, 204, 214), r=2)
    caret_y = 12 + DOC_CARET_LINE * DOC_PITCH - scroll
    typed_w = 0.0
    if st["typed"]:
        doc.text(12, caret_y + 4.5, st["typed"], 12, (32, 36, 44))
        typed_w = text_width(st["typed"], 12, scale) + 1
    if st["caret"]:
        doc.rect((12 + typed_w, caret_y - 7, 13.5 + typed_w, caret_y + 7), fill=(32, 36, 44))
    # 捲軸
    total = 12 + len(DOC_LINES) * DOC_PITCH
    thumb_h = view_h * view_h / total
    thumb_y = 4 + (view_h - 8 - thumb_h) * scroll / max(1, total - view_h)
    doc.rect((view_w - 8, 4, view_w - 4, view_h - 4), fill=(226, 230, 236), r=2)
    doc.rect((view_w - 8, thumb_y, view_w - 4, thumb_y + thumb_h), fill=(160, 168, 181), r=2)
    cv.paste(doc, x0 + 1, y0 + DOC_TITLE_H + 1)

    # 遠端游標上的點擊圈（示意用，App 本身不畫這個）
    if st["click"] is not None:
        p = st["click"]
        cx, cy = st["cursor"][0] * PW, st["cursor"][1] * PH
        cv.circle(cx, cy, 6 + 16 * p, outline=(61, 123, 224, round(230 * (1 - p))), width=2)
    return cv.im


def draw_keyboard(cv: Cv, top: float, key_hit: int | None) -> None:
    """系統的螢幕鍵盤，簡化成沒有字的按鍵。"""
    cv.rect((0, top, SW, SH), fill=C_KB)
    rows = [10, 9, 7]
    key_h, gap, margin = 44, 6, 6
    unit = (SW - 2 * margin - 9 * gap) / 10
    # 打每一個字的時候亮一下的按鍵：(列, 第幾個)
    hits = [(1, 5), (0, 2), (1, 8), (1, 8), (0, 8), (0, 0)]
    hit = hits[key_hit] if key_hit is not None else None
    y = top + 10
    for r, count in enumerate(rows):
        width = count * unit + (count - 1) * gap
        x = (SW - width) / 2
        if r == 2:
            cv.rect((margin, y, x - gap, y + key_h), fill=C_KEY_ALT, r=6)
            cv.rect((x + width + gap, y, SW - margin, y + key_h), fill=C_KEY_ALT, r=6)
        for i in range(count):
            color = C_KEY_HIT if hit == (r, i) else C_KEY
            cv.rect((x + i * (unit + gap), y, x + i * (unit + gap) + unit, y + key_h), fill=color, r=6)
        y += key_h + gap
    side = unit * 1.5 + gap * 0.5
    cv.rect((margin, y, margin + side, y + key_h), fill=C_KEY_ALT, r=6)
    cv.rect((margin + side + gap, y, SW - margin - side - gap, y + key_h), fill=C_KEY, r=6)
    cv.rect((SW - margin - side, y, SW - margin, y + key_h), fill=C_KEY_ALT, r=6)


def draw_screen(st: dict, scale: int) -> Image.Image:
    """手機螢幕裡的內容，排法照 activity_main.xml。"""
    cv = Cv(SW, SH, C_APP, scale)

    # 狀態列（時間、訊號、電池都是示意）
    cv.text(22, 21, "10:24", 15, C_TEXT)
    for i in range(4):
        cv.rect((SW - 76 + i * 6, 19 - 3 * (i + 1), SW - 72 + i * 6, 20), fill=C_TEXT, r=1)
    cv.rect((SW - 44, 9, SW - 22, 21), outline=C_TEXT, width=1.2, r=3)
    cv.rect((SW - 42, 11, SW - 29, 19), fill=C_TEXT, r=1.5)
    cv.rect((SW - 21, 12.5, SW - 19, 17.5), fill=C_TEXT, r=1)

    pressed = st["pressed"]

    if st["panel"] == "connect":
        pad = 31
        y = STATUS_H + pad
        cv.text(pad, y + 18, S_HOST_LABEL, 18, C_SECOND)
        cv.text(pad + 4, y + 64, SAMPLE_HOST, 22, C_TEXT)
        cv.line(pad + 4, y + 80, SW - pad - 4, y + 80, fill=C_HINT, width=1)
        y += 26 + 63 + 21
        cv.text(pad, y + 18, S_TOKEN_LABEL, 18, C_SECOND)
        cv.text(pad + 4, y + 64, SAMPLE_TOKEN_DOTS, 22, C_TEXT)
        cv.line(pad + 4, y + 80, SW - pad - 4, y + 80, fill=C_ACCENT, width=2)
        y += 26 + 63 + 31
        fill = (108, 150, 220) if pressed == S_CONNECT else C_ACCENT
        cv.rect((pad + 4, y + 6, SW - pad - 4, y + 57), fill=fill, r=6)
        cv.text(SW / 2, y + 38.5, S_CONNECT, 20, C_ON_ACCENT, anchor="m")
    else:
        # 上面一列：狀態文字（最多兩行）和右邊的按鈕
        top = STATUS_H
        buttons = toolbar_buttons(st["sas"])
        first = min(x0 for x0, _ in buttons.values())
        lines = wrap(st["status"], 18, first - 16 - 6)
        mid = top + TOOLBAR_H / 2
        if len(lines) == 1:
            cv.text(16, mid + 6.5, lines[0], 18, C_TEXT)
        else:
            cv.text(16, mid - 4.5, lines[0], 18, C_TEXT)
            cv.text(16, mid + 18.5, lines[1], 18, C_TEXT)
        for label, (x0, x1) in buttons.items():
            if pressed == label:
                cv.rect((x0 + 3, top + 10, x1 - 3, top + TOOLBAR_H - 10), fill=(255, 255, 255, 36), r=6)
            cv.text((x0 + x1) / 2, mid + 6.5, label, 18, C_ACCENT, anchor="m")

        # 遠端畫面區域：黑底，影像等比例縮放後置中
        kb_top = APP_BOTTOM - KB_H * st["kb"]
        view_top = top + TOOLBAR_H
        view_bottom = kb_top - (ROW_H if st["text_row"] else 0)
        cv.rect((0, view_top, SW, view_bottom), fill=(0, 0, 0))
        pic_top = view_top + (view_bottom - view_top - PH) / 2
        if st["desktop"] > 0:
            desk = draw_desktop(st, scale)
            if st["desktop"] < 1:
                desk = Image.blend(Image.new("RGB", desk.size, (0, 0, 0)), desk, st["desktop"])
            cv.paste(desk, 0, pic_top)
            # 本地畫的游標：白色圓點（RemoteSessionView.dispatchDraw）
            cx = st["cursor"][0] * PW
            cy = pic_top + st["cursor"][1] * PH
            cv.circle(cx + 1, cy + 1.5, 6.5, fill=(0, 0, 0, 120))
            cv.circle(cx, cy, 5.5, fill=(255, 255, 255))

        # 文字輸入列：按「鍵盤」才出現
        if st["text_row"]:
            row_top = view_bottom
            cv.rect((0, row_top, SW, row_top + ROW_H), fill=C_APP)
            row_buttons = text_row_buttons()
            edit_right = min(x0 for x0, _ in row_buttons.values()) - 6
            base = row_top + ROW_H / 2 + 7
            if st["input"]:
                cv.text(14, base, st["input"], 20, C_TEXT)
                caret_x = 14 + text_width(st["input"], 20, scale) + 2
            else:
                cv.text(18, base, S_TEXT_HINT, 20, C_HINT)
                caret_x = 14
            cv.rect((caret_x, base - 19, caret_x + 1.5, base + 5), fill=C_ACCENT)
            cv.line(14, row_top + ROW_H - 12, edit_right, row_top + ROW_H - 12, fill=C_ACCENT, width=2)
            for label, (x0, x1) in row_buttons.items():
                if pressed == label:
                    cv.rect((x0 + 3, row_top + 10, x1 - 3, row_top + ROW_H - 10), fill=(255, 255, 255, 36), r=6)
                cv.text((x0 + x1) / 2, base - 1, label, 18, C_ACCENT, anchor="m")
        if st["kb"] > 0:
            draw_keyboard(cv, kb_top, st["key_hit"])

    # 導覽列的橫條
    cv.rect((SW / 2 - 55, SH - 14, SW / 2 + 55, SH - 10), fill=(138, 143, 152), r=2)

    # 手指和輕點的圈（示意用）
    for x, y, p in st["ripples"]:
        cv.circle(x, y, 16 + 22 * p, outline=(255, 255, 255, round(210 * (1 - p))), width=2.5)
    for x, y, a in st["fingers"]:
        cv.circle(x, y, 21, fill=(255, 255, 255, round(70 * a)), outline=(255, 255, 255, round(225 * a)), width=2)
    return cv.im


@lru_cache(maxsize=None)
def screen_mask(scale: int) -> Image.Image:
    mask = Image.new("L", (SW * scale, SH * scale), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, SW * scale - 1, SH * scale - 1], radius=34 * scale, fill=255)
    return mask


@lru_cache(maxsize=None)
def banner(scale: int) -> Image.Image:
    """最上面的橫幅。放大 4 倍畫，描邊才能細到半個像素。"""
    cv = Cv(MW, BANNER_H, C_BANNER, scale=4)
    cv.text(MW / 2, BANNER_H / 2 + 12, BANNER_MOCKUP, 33, C_BANNER_TEXT, stroke=0.5, anchor="m")
    return cv.im.resize((MW * scale, BANNER_H * scale), Image.LANCZOS)


def render_mock(t: float | None, scale: int = 2) -> Image.Image:
    """畫一格。t 是 None 時畫「空白格」：只有橫幅和螢幕全暗的手機，循環接縫用。"""
    cv = Cv(MW, MH, C_PAGE, scale)

    # 橫幅：每一格都有，字要大、對比要高
    cv.paste(banner(scale), 0, 0)

    # 手機外框
    cv.rect(PHONE, fill=C_PHONE, outline=C_PHONE_EDGE, width=2, r=46)
    if t is None:
        step = -1
    else:
        st = mock_state(t)
        step = st["step"]
        cv.paste(draw_screen(st, scale), PHONE[0] + BEZEL, PHONE[1] + BEZEL, screen_mask(scale))
        # 說明文字
        cv.text(MW / 2, 1082, CAPTIONS[step], 23, (230, 233, 238), anchor="m")

    # 進度點
    n = len(CAPTIONS)
    gap = 20
    x = MW / 2 - (n - 1) * gap / 2
    for i in range(n):
        if i == step:
            cv.rect((x - 9, 1105, x + 9, 1113), fill=C_ACCENT, r=4)
        else:
            cv.circle(x, 1109, 3.5, fill=(74, 80, 92))
        x += gap
    return cv.finish()


def make_mockup() -> None:
    check_glyphs(
        "".join(CAPTIONS) + BANNER_MOCKUP + S_HOST_LABEL + S_TOKEN_LABEL + S_CONNECT + S_DISCONNECT + S_KEYBOARD
        + S_SAS + S_TEXT_HINT + S_SEND + S_KEY_ENTER + S_KEY_BACKSPACE + S_STATUS_CONNECTING + S_STATUS_CONNECTED
        + S_STATUS_RECONNECTING + SAMPLE_HOST + SAMPLE_TOKEN_DOTS + SAMPLE_TEXT + "便條圖表清單10:24",
        mono=False,
    )
    count = round(T_END * 1000 / FRAME_MS)
    first = render_mock(0.0)
    last = render_mock(T_FADE - 0.001)
    blank = render_mock(None)
    frames: list[Image.Image] = []
    for i in range(count):
        t = i * FRAME_MS / 1000
        if t >= T_FADE:
            # 最後幾格：螢幕先暗下去，再亮成第一格，循環的接縫才不會跳。
            # 不直接把最後一格疊到第一格上，兩邊的字疊在一起很難看。
            u = seg(t, T_FADE - FRAME_MS / 1000, T_END)
            if u < 0.5:
                frames.append(Image.blend(last, blank, u * 2))
            else:
                frames.append(Image.blend(blank, first, u * 2 - 1))
        else:
            frames.append(render_mock(t))
    samples = [render_mock(t) for t in (0.0, 1.3, 2.4, 3.6, 5.0, 6.1, 7.4, 9.0, 10.2, 11.3, 13.5)]
    save_gif("ui-mockup.gif", frames, [FRAME_MS] * count, samples)

    still = render_mock(5.0)
    still.save(OUT / "ui-mockup-still.png", optimize=True)
    print(f"ui-mockup-still.png: {still.width}x{still.height}（第四幕，t = 5.0 秒）")


# ---------------------------------------------------------------------------


def main() -> int:
    parser = argparse.ArgumentParser(description="產生 docs/showcase/ 裡的圖片")
    parser.add_argument("--only", choices=["terminal", "replay", "mockup"], help="只畫其中一類")
    parser.add_argument("--write-summary", action="store_true", help="從 terminal-tests.txt 重新產生 terminal-tests-summary.txt")
    args = parser.parse_args()

    if args.only in (None, "terminal", "replay") or args.write_summary:
        summary = load_summary(args.write_summary)
    if args.only in (None, "terminal"):
        make_terminal_png("terminal-tests-summary.txt", "terminal-tests.png", summary)
        make_terminal_png("terminal-smoke-usage.txt", "terminal-smoke-usage.png")
    if args.only in (None, "replay"):
        make_replay_gif(summary)
    if args.only in (None, "mockup"):
        make_mockup()
    return 0


if __name__ == "__main__":
    sys.exit(main())
