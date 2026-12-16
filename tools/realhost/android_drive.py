#!/usr/bin/env python3
"""在模擬器裡操作 TailDesk，連上同一台機器上的真 TailRemote 主機，把看到的畫面存下來。

只透過 adb 操作畫面（點欄位、打字、按按鈕），App 本身沒有為了這個測試多開任何入口。
token 從檔案讀，不會印出來；所有輸出都先把 token 換掉。
截圖除了存檔，最後也用 base64 印在紀錄裡（-----BEGIN SHOT 檔名----- 到 -----END SHOT-----）。
"""

import argparse
import base64
import os
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

PKG = "com.taildesk.mobile"
ACT = PKG + "/.MainActivity"
CONNECTED = "已連線"
TYPED = "Hello from TailDesk on Android"
TYPED_2 = "typed live over WebRTC"

SECRETS = []
T0 = time.time()

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:  # noqa: BLE001
    pass


# 沒有硬體加速的模擬器慢很多：RH_SLOW 是所有等待和 adb 逾時的倍數
SLOW = max(1.0, float(os.environ.get("RH_SLOW", "1") or "1"))


def nap(seconds):
    time.sleep(seconds * SLOW)


def redact(text):
    for s in SECRETS:
        if s:
            text = text.replace(s, "<token>")
    text = re.sub(r"(?i)(token=)[A-Za-z0-9_\-.~%+/=]+", r"\1<token>", text)
    text = re.sub(r"(?i)(tr_direct[A-Za-z0-9_]*=)[^;\s\"']+", r"\1<cookie>", text)
    return text


def say(msg=""):
    line = "[%6.1fs] %s" % (time.time() - T0, redact(str(msg)))
    sys.stdout.write(line + "\n")
    sys.stdout.flush()


class Adb:
    def __init__(self, path):
        self.path = path

    def run(self, *args, timeout=30, binary=False):
        try:
            p = subprocess.run([self.path] + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout * SLOW)
        except subprocess.TimeoutExpired:
            return b"" if binary else ""
        if binary:
            return p.stdout
        return (p.stdout + p.stderr).decode("utf-8", "replace").replace("\r", "")

    def shell(self, cmd, timeout=30):
        return self.run("shell", cmd, timeout=timeout)


class Ui:
    """畫面上各個元件的位置。先用 uiautomator，拿不到就退回 dumpsys 的 view 階層。"""

    def __init__(self, adb):
        self.adb = adb
        self.nodes = {}
        self.source = "none"

    def refresh(self):
        self.nodes = {}
        for _ in range(3):
            out = self.adb.shell("uiautomator dump /sdcard/rh-ui.xml", timeout=25)
            if "dumped to" in out:
                xml = self.adb.run("exec-out", "cat", "/sdcard/rh-ui.xml", timeout=15)
                if self._parse_xml(xml):
                    self.source = "uiautomator"
                    return True
            nap(0.7)
        if self._parse_dumpsys(self.adb.shell("dumpsys activity top", timeout=20)):
            self.source = "dumpsys"
            return True
        self.source = "none"
        return False

    def _parse_xml(self, xml):
        start = xml.find("<?xml")
        if start < 0:
            start = xml.find("<hierarchy")
        if start < 0:
            return False
        try:
            root = ET.fromstring(xml[start:])
        except ET.ParseError:
            return False
        for n in root.iter("node"):
            rid = n.get("resource-id", "")
            if not rid.startswith(PKG + ":id/"):
                continue
            m = re.match(r"\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]", n.get("bounds", ""))
            if not m:
                continue
            l, t, r, b = map(int, m.groups())
            if r <= l or b <= t:
                continue
            self.nodes[rid.split("/", 1)[1]] = {"bounds": (l, t, r, b), "text": n.get("text", "")}
        return bool(self.nodes)

    def _parse_dumpsys(self, text):
        # 每一行：縮排 + 類別{雜湊 旗標 旗標 左,上-右,下 #id app:id/名字}，座標相對於上一層
        if "View Hierarchy" not in text:
            return False
        part = text.split("View Hierarchy", 1)[1]
        stack = []
        line_re = re.compile(r"^(\s*)\S+\{\S+ (\S+) \S+ (-?\d+),(-?\d+)-(-?\d+),(-?\d+)(?: #\S+ (\S+))?")
        for line in part.splitlines():
            m = line_re.match(line)
            if not m:
                if stack and line.strip() and not line.startswith(" "):
                    break
                continue
            depth = len(m.group(1))
            flags = m.group(2)
            l, t, r, b = int(m.group(3)), int(m.group(4)), int(m.group(5)), int(m.group(6))
            while stack and stack[-1][0] >= depth:
                stack.pop()
            ox = stack[-1][1] if stack else 0
            oy = stack[-1][2] if stack else 0
            shown = (stack[-1][3] if stack else True) and flags.startswith("V")
            stack.append((depth, ox + l, oy + t, shown))
            name = (m.group(7) or "").rstrip("}")
            if shown and name.startswith("app:id/") and r > l and b > t:
                self.nodes[name.split("/", 1)[1]] = {"bounds": (ox + l, oy + t, ox + r, oy + b), "text": None}
        return bool(self.nodes)

    def has(self, name):
        return name in self.nodes

    def text(self, name):
        n = self.nodes.get(name)
        return None if n is None else n["text"]

    def center(self, name):
        l, t, r, b = self.nodes[name]["bounds"]
        return (l + r) // 2, (t + b) // 2

    def bounds(self, name):
        return self.nodes[name]["bounds"]


class Driver:
    def __init__(self, args):
        self.adb = Adb(args.adb)
        self.ui = Ui(self.adb)
        self.out = args.out
        self.host_tools = args.host_tools
        self.shots = []
        self.connected_how = ""
        os.makedirs(self.out, exist_ok=True)

    # ---- 主機那一側 ----
    def host(self, action, path=None):
        if not self.host_tools:
            return ""
        cmd = ["pwsh", "-NoProfile", "-File", self.host_tools, "-Action", action]
        if path:
            cmd += ["-Path", path]
        try:
            p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            return p.stdout.decode("utf-8", "replace").replace("\r", "")
        except Exception as e:  # noqa: BLE001
            return "host tool failed: %s" % e

    def host_shot(self, name):
        path = os.path.join(self.out, name + ".png")
        say(self.host("shot", path).strip())
        if os.path.exists(path):
            self.shots.append(path)

    def host_cursor(self):
        m = re.search(r"CURSOR (-?\d+),(-?\d+)", self.host("cursor"))
        return (int(m.group(1)), int(m.group(2))) if m else None

    def host_notepad_text(self):
        out = self.host("notepad-text")
        m = re.search(r"-----BEGIN NOTEPAD TEXT-----\n(.*)-----END NOTEPAD TEXT-----", out, re.S)
        if not m:
            say(out.strip())
            return None
        return m.group(1)

    # ---- 手機那一側 ----
    def shot(self, name):
        path = os.path.join(self.out, name + ".png")
        data = self.adb.run("exec-out", "screencap", "-p", binary=True, timeout=30)
        if data[:8] != b"\x89PNG\r\n\x1a\n":
            say("screenshot %s failed (%d bytes)" % (name, len(data)))
            return
        with open(path, "wb") as f:
            f.write(data)
        self.shots.append(path)
        say("phone screenshot: %s.png %d bytes" % (name, len(data)))

    def tap(self, name):
        x, y = self.ui.center(name)
        self.adb.shell("input tap %d %d" % (x, y))
        say("tap %s (%d,%d)" % (name, x, y))

    def type_text(self, text, secret=False):
        arg = text.replace(" ", "%s")
        if not re.fullmatch(r"[A-Za-z0-9_%.:/\-+=~@,]+", arg):
            raise RuntimeError("text has characters this driver does not type")
        self.adb.shell("input text '%s'" % arg, timeout=40)
        say("typed %s" % ("<%d characters>" % len(text) if secret else text))

    def hide_keyboard_if_shown(self):
        if "mInputShown=true" in self.adb.shell("dumpsys input_method"):
            self.adb.shell("input keyevent 4")
            nap(0.8)
            say("soft keyboard was up, closed it")

    def app_alive(self):
        return bool(self.adb.shell("pidof " + PKG).strip())

    def launch(self, fresh=True, demo=None):
        if fresh:
            self.adb.shell("am force-stop " + PKG)
            if demo is None:
                self.adb.shell("pm clear " + PKG)
        cmd = "am start -W -n " + ACT
        if demo:
            cmd += " --es demo " + demo
        say(self.adb.shell(cmd, timeout=40).strip().replace("\n", " | "))
        nap(2.5)

    def state_line(self):
        page = "session" if self.ui.has("session_view") else ("connect" if self.ui.has("connect_button") else "?")
        bits = ["page=" + page, "ui=" + self.ui.source]
        for k in ("status_text", "overlay_title", "overlay_detail", "connect_message"):
            v = self.ui.text(k)
            if v:
                bits.append("%s=%r" % (k, v))
        return " ".join(bits)

    def connect(self, base, token, tag):
        """回傳 True（看到「已連線」）、False（沒連上）。"""
        say("---- connect attempt %s: %s ----" % (tag, base))
        self.launch(fresh=True)
        if not self.ui.refresh() or not self.ui.has("host_input"):
            say("connect page not found: " + self.state_line())
            self.shot("rh-%s-no-connect-page" % tag)
            return False
        self.shot("rh-%s-00-connect-empty" % tag)
        self.tap("host_input")
        nap(0.6)
        self.type_text(base)
        self.hide_keyboard_if_shown()
        self.ui.refresh()
        self.tap("token_input")
        nap(0.6)
        self.type_text(token, secret=True)
        self.hide_keyboard_if_shown()
        nap(0.5)
        self.ui.refresh()
        say("fields: host_input=%r" % self.ui.text("host_input"))
        self.shot("rh-%s-01-connect-filled" % tag)
        if not self.ui.has("connect_button"):
            say("connect button not visible: " + self.state_line())
            return False
        t_tap = time.time()
        self.tap("connect_button")
        seen = []
        first = True
        layout_hits = 0
        deadline = time.time() + 50 * SLOW
        while time.time() < deadline:
            nap(0.4 if first else 1.2)
            ok = self.ui.refresh()
            line = self.state_line() if ok else "ui unreadable"
            if not seen or seen[-1] != line:
                seen.append(line)
                say("+%.1fs %s" % (time.time() - t_tap, line))
            if first:
                self.shot("rh-%s-02-after-tap" % tag)
                first = False
            if not self.app_alive():
                say("APP_DIED during connect")
                self.crash_log()
                return False
            st = self.ui.text("status_text") or ""
            if self.ui.has("session_view") and CONNECTED in st:
                say("CONNECT_SECONDS %.1f (tap to the status chip reading connected; includes polling delay)" % (time.time() - t_tap))
                self.connected_how = "status chip text"
                return True
            if ok and self.ui.source == "dumpsys" and self.ui.has("session_view") and not self.ui.has("overlay"):
                # 讀不到文字時只能看版面：連線頁收起來、遮罩也收起來。這不算讀到「已連線」，要看截圖
                layout_hits += 1
                if layout_hits >= 3:
                    say("status text unreadable; session page is up with no overlay for 3 polls")
                    self.connected_how = "layout only (text unreadable)"
                    return True
            else:
                layout_hits = 0
            if self.ui.has("connect_button") and (self.ui.text("connect_message") or "") and time.time() - t_tap > 3:
                # 回到連線頁而且有錯誤訊息：這次失敗了
                break
        say("not connected: " + self.state_line())
        self.shot("rh-%s-fail" % tag)
        self.app_log()
        return False

    def crash_log(self):
        out = self.adb.run("logcat", "-d", "-t", "800", timeout=30)
        keep = []
        hit = 0
        for line in out.splitlines():
            if re.search(r"FATAL EXCEPTION|UnsatisfiedLinkError|Fatal signal|panicked", line):
                hit = 45
            if hit > 0:
                keep.append(line)
                hit -= 1
        say("-----BEGIN CRASH LOG-----")
        for line in keep[:160]:
            say(line)
        say("-----END CRASH LOG-----")

    def app_log(self):
        pid = self.adb.shell("pidof " + PKG).strip()
        out = self.adb.run("logcat", "-d", "-t", "1500", timeout=30)
        lines = [l for l in out.splitlines() if (pid and (" %s " % pid) in l) or re.search(r"taildesk|tr_ffi|tr-rtc|str0m|MediaCodec.*(rror|fail)", l, re.I)]
        say("-----BEGIN APP LOG (last %d of %d matching lines)-----" % (min(len(lines), 120), len(lines)))
        for line in lines[-120:]:
            say(line[:400])
        say("-----END APP LOG-----")

    def set_rotation(self, landscape):
        self.adb.shell("settings put system accelerometer_rotation 0")
        self.adb.shell("settings put system user_rotation %d" % (1 if landscape else 0))
        nap(3.0)

    def session(self):
        results = {}
        nap(3.0)
        self.shot("rh-10-session-portrait")
        self.host_shot("rh-host-10-during-session")
        st = self.host("status")
        say("host status while connected:\n" + st.strip())
        results["HOST_LISTS_SESSION"] = bool(re.search(r"(?im)^\s*Sessions:\s*(?!none)\S", st))

        # 打字：主機那邊先把記事本叫到最前面，手機開鍵盤列、打字、送出
        say(self.host("activate").strip())
        before = self.host_notepad_text()
        self.ui.refresh()
        if self.ui.has("keyboard_button"):
            self.tap("keyboard_button")
            nap(1.2)
            self.ui.refresh()
        if self.ui.has("text_input") and self.ui.has("send_button"):
            self.tap("text_input")
            nap(0.6)
            self.type_text(TYPED)
            self.hide_keyboard_if_shown()
            nap(0.6)
            self.ui.refresh()
            self.shot("rh-11-typing-before-send")
            if self.ui.has("send_button"):
                self.tap("send_button")
            nap(3.0)
            self.shot("rh-12-typed-portrait")
            self.host_shot("rh-host-12-after-typing")
            after = self.host_notepad_text()
            if after is None:
                results["TYPED_TEXT_ON_HOST"] = "unknown (could not read Notepad)"
            else:
                results["TYPED_TEXT_ON_HOST"] = (TYPED in after) and (before is None or TYPED not in before)
                say("notepad tail: %r" % after[-120:])
        else:
            say("key panel not found: " + self.state_line())
            results["TYPED_TEXT_ON_HOST"] = "not run (key panel not found)"

        # 指標：在遠端畫面上滑一下，看主機的游標有沒有動
        self.ui.refresh()
        if self.ui.has("session_view"):
            l, t, r, b = self.ui.bounds("session_view")
            cx, cy = (l + r) // 2, (t + b) // 2
            c0 = self.host_cursor()
            self.adb.shell("input swipe %d %d %d %d 700" % (cx - 120, cy - 40, cx + 160, cy + 90))
            nap(1.5)
            c1 = self.host_cursor()
            say("host cursor before %s after %s" % (c0, c1))
            results["POINTER_MOVED_ON_HOST"] = (c0 != c1) if (c0 and c1) else "unknown"
            self.shot("rh-13-after-pointer")
            self.host_shot("rh-host-13-after-pointer")

        # 把鍵盤列收起來，截乾淨的直向和橫向
        self.ui.refresh()
        if self.ui.has("key_panel") and self.ui.has("keyboard_button"):
            self.tap("keyboard_button")
            nap(1.2)
        self.shot("rh-14-session-portrait-clean")
        self.set_rotation(True)
        self.shot("rh-15-session-landscape")
        ok = self.ui.refresh()
        say("after rotation: " + (self.state_line() if ok else "ui unreadable"))
        results["STILL_CONNECTED_AFTER_ROTATION"] = CONNECTED in (self.ui.text("status_text") or "")

        # 橫向錄一小段真的連線畫面：一邊移動指標一邊打第二句
        try:
            self.record_clip()
        except Exception as e:  # noqa: BLE001
            say("recording failed: %s" % e)
        self.shot("rh-16-session-landscape-after")
        self.host_shot("rh-host-16-end")
        self.set_rotation(False)

        # 再放著一下，確認還連著
        nap(12)
        ok = self.ui.refresh()
        say("after holding: " + (self.state_line() if ok else "ui unreadable"))
        results["STILL_CONNECTED_AT_END"] = CONNECTED in (self.ui.text("status_text") or "")
        self.shot("rh-17-session-end")

        # 中斷
        if self.ui.has("disconnect_button"):
            self.tap("disconnect_button")
            nap(4.0)
            self.ui.refresh()
            say("after disconnect: " + self.state_line())
            self.shot("rh-18-after-disconnect")
            st = self.host("status")
            say("host status after disconnect:\n" + st.strip())
            results["HOST_SESSION_GONE_AFTER_DISCONNECT"] = bool(re.search(r"(?im)^\s*Sessions:\s*none", st))
        return results

    def record_clip(self):
        remote = "/sdcard/rh-clip.mp4"
        self.adb.shell("rm -f " + remote)
        say(self.host("activate").strip())
        self.ui.refresh()
        if not (self.ui.has("session_view") and self.ui.has("keyboard_button")):
            say("clip skipped: " + self.state_line())
            return
        l, t, r, b = self.ui.bounds("session_view")
        cx, cy = (l + r) // 2, (t + b) // 2
        kx, ky = self.ui.center("keyboard_button")
        rec = subprocess.Popen(
            [self.adb.path, "shell", "screenrecord --time-limit 14 --bit-rate 2500000 --size 1200x540 " + remote],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        nap(1.5)
        self.adb.shell("input tap %d %d" % (kx, ky))
        nap(0.8)
        self.ui.refresh()
        if self.ui.has("text_input") and self.ui.has("send_button"):
            sx, sy = self.ui.center("send_button")
            self.tap("text_input")
            self.type_text(TYPED_2)
            self.adb.shell("input tap %d %d" % (sx, sy))
            nap(1.2)
        self.adb.shell("input tap %d %d" % (kx, ky))
        nap(0.6)
        self.adb.shell("input swipe %d %d %d %d 900" % (cx - 300, cy - 120, cx + 200, cy + 60))
        self.adb.shell("input swipe %d %d %d %d 900" % (cx + 200, cy + 60, cx - 100, cy + 150))
        try:
            out, _ = rec.communicate(timeout=30 * SLOW)
            say("screenrecord: " + out.decode("utf-8", "replace").strip()[:200])
        except subprocess.TimeoutExpired:
            rec.kill()
        nap(1.0)
        local = os.path.join(self.out, "rh-clip-landscape.mp4")
        say(self.adb.run("pull", remote, local, timeout=60).strip()[:200])
        if os.path.exists(local) and os.path.getsize(local) > 20000:
            self.shots.append(local)
            say("clip: %d bytes" % os.path.getsize(local))
        after = self.host_notepad_text()
        if after is not None:
            say("SECOND_TEXT_ON_HOST %s" % (TYPED_2 in after))

    def demo_shots(self):
        """示範模式的新標籤長什麼樣：只是看畫面，跟真連線無關，檔名也分開。"""
        self.set_rotation(False)
        for state in ("session", "keys"):
            self.launch(fresh=True, demo=state)
            self.shot("demo-%s-portrait" % state)
        self.set_rotation(True)
        self.launch(fresh=True, demo="session")
        self.shot("demo-session-landscape")
        self.set_rotation(False)

    def emit(self):
        for path in self.shots:
            name = os.path.basename(path)
            with open(path, "rb") as f:
                data = base64.b64encode(f.read()).decode("ascii")
            sys.stdout.write("-----BEGIN SHOT %s-----\n" % name)
            for i in range(0, len(data), 1000):
                sys.stdout.write(data[i:i + 1000] + "\n")
            sys.stdout.write("-----END SHOT-----\n")
            sys.stdout.flush()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--adb", required=True)
    ap.add_argument("--url-file", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--host-tools", default="")
    ap.add_argument("--no-emit", action="store_true")
    args = ap.parse_args()

    with open(args.url_file, "r", encoding="utf-8-sig") as f:
        url = f.read().strip()
    m = re.match(r"^(http://(\d+\.\d+\.\d+\.\d+):(\d+))/?\?token=(\S+)$", url)
    if not m:
        print("DRIVE_RESULT: the Direct URL file is not in the expected form")
        return 2
    base, ip, port, token = m.group(1), m.group(2), m.group(3), m.group(4)
    SECRETS.append(token)

    d = Driver(args)
    rc = 1
    try:
        d.adb.shell("settings put global window_animation_scale 0")
        d.adb.shell("settings put global transition_animation_scale 0")
        d.adb.shell("settings put global animator_duration_scale 0")
        d.set_rotation(False)
        d.adb.run("logcat", "-c")
        say("host address the phone will use: %s (token: %d characters, not shown)" % (base, len(token)))
        say("emulator can reach the host port: " + d.adb.shell(
            "toybox nc -w 3 %s %s < /dev/null > /dev/null 2>&1; echo nc-exit=$?" % (ip, port), timeout=15).strip()[:200])

        connected = d.connect(base, token, "a")
        via = base
        if not connected:
            alt = "http://10.0.2.2:" + port
            connected = d.connect(alt, token, "b")
            via = alt
        if not connected:
            print("DRIVE_RESULT: the app did not reach the connected state on either address")
        else:
            say("connected through " + via)
            results = d.session()
            print("-----BEGIN RESULTS-----")
            print("CONNECTED_VIA %s" % via)
            print("CONNECTED_SEEN_BY %s" % d.connected_how)
            for k, v in results.items():
                print("%s %s" % (k, v))
            print("-----END RESULTS-----")
            print("DRIVE_RESULT: the app showed the connected state against the real host; see the screenshots for what was on screen")
            rc = 0
        try:
            d.demo_shots()
        except Exception as e:  # noqa: BLE001
            say("demo screenshots failed: %s" % e)
    except Exception as e:  # noqa: BLE001
        say("driver error: %r" % (e,))
        try:
            d.shot("rh-driver-error")
        except Exception:  # noqa: BLE001
            pass
    finally:
        sys.stdout.flush()
        if not args.no_emit:
            d.emit()
    return rc


if __name__ == "__main__":
    sys.exit(main())
