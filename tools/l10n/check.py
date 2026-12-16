#!/usr/bin/env python3
# 多語系字串檢查：Android 的 strings.xml 和 iOS 的 Localizable.strings。
#
# 只用 Python 標準函式庫，不需要 Android SDK 或 Xcode，在 CI 的 Linux 工作和本機都能跑：
#
#     python3 tools/l10n/check.py
#
# 檢查的內容
#   Android（android/app/src/main/res/values*/strings.xml）
#     - 每個檔都是格式正確的 XML
#     - 翻譯檔的鍵和預設檔（values/，英文）裡「要翻譯的鍵」完全一樣，順序也一樣；
#       translatable="false" 的鍵不能出現在翻譯檔
#     - 同一個鍵在每個語言的參數（%1$s、%2$d…）一樣；一句有兩個以上參數時都要寫位置
#     - 沒有漏掉反斜線的 ' 和 "，開頭不是 @ 或 ?，內容不是空的
#     - res/xml/locales_config.xml 列的語言和 values-*/ 資料夾對得上，AndroidManifest.xml 有引用它
#     - real-host 腳本要比對的那幾句英文沒有被改掉（見 ANDROID_FIXED）
#   iOS（ios/TailDesk/Resources/*.lproj/Localizable.strings，檔案存在才檢查）
#     - 每個檔都讀得懂，沒有重複的鍵
#     - 每個語言的鍵一樣，同一個鍵的參數（%@、%1$@…）一樣
#
# 不檢查的：翻譯的內容對不對、畫面上放不放得下、Android 和 iOS 兩邊的鍵是否一致。
# 有任何問題就列出來並以非零結束；全部通過時印一小段摘要。

from __future__ import annotations

import argparse
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Dict, List, Optional, Tuple

# 預設語言（res/values/）是英文
ANDROID_DEFAULT_LOCALE = "en"

# values-<限定詞> 對到 locales_config.xml 裡的寫法。沒有列在這裡的限定詞，
# 兩個字母的語言碼直接照用（values-ja 就是 ja）。
ANDROID_QUALIFIER_TO_LOCALE = {
    "zh-rTW": "zh-Hant",
    "zh-rCN": "zh-Hans",
}

# tools/realhost/android_drive.py 會拿畫面上的文字比對這幾句，預設語言裡不能改
ANDROID_FIXED = {
    "status_connected": "Connected",
    "chip_connected": "Connected",
}

# Android（java.util.Formatter）和 iOS（NSString）共用的參數寫法：
# %[位置$][旗標][寬度][.精度][長度]轉換字元，%% 是百分號本身
PLACEHOLDER = re.compile(
    r"%(?:(\d+)\$)?[-#+ 0,(]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j)?([@a-zA-Z%])"
)

Placeholders = List[Tuple[int, str]]


class Report:
    """收集問題，最後一起印"""

    def __init__(self) -> None:
        self.problems: List[str] = []

    def add(self, where: str, message: str) -> None:
        self.problems.append("%s: %s" % (where, message))


def placeholders(text: str) -> Tuple[Placeholders, int]:
    """回傳（排序後的（位置, 轉換字元）清單, 沒寫位置的參數個數）"""
    found: Placeholders = []
    unnumbered = 0
    for match in PLACEHOLDER.finditer(text):
        position, kind = match.group(1), match.group(2)
        if kind == "%" or (kind == "n" and position is None):
            # %% 和 %n 不是參數
            continue
        if position is None:
            unnumbered += 1
            found.append((unnumbered, kind))
        else:
            found.append((int(position), kind))
    return sorted(found), unnumbered


def show(items: Placeholders) -> str:
    if not items:
        return "none"
    return " ".join("%%%d$%s" % (position, kind) for position, kind in items)


# ---------------------------------------------------------------- Android

def unescaped(text: str, quote: str) -> bool:
    """有沒有前面缺反斜線的引號"""
    backslashes = 0
    for char in text:
        if char == "\\":
            backslashes += 1
            continue
        if char == quote and backslashes % 2 == 0:
            return True
        backslashes = 0
    return False


def read_android(path: Path, report: Report) -> Optional[List[Tuple[str, str, bool]]]:
    """讀一個 strings.xml，回傳（鍵, 文字, 是否要翻譯）的清單；XML 壞掉時回傳 None"""
    where = str(path)
    try:
        root = ET.parse(str(path)).getroot()
    except (ET.ParseError, OSError) as error:
        report.add(where, "not well-formed XML (%s)" % error)
        return None
    if root.tag != "resources":
        report.add(where, "root element is <%s>, expected <resources>" % root.tag)
        return None
    entries: List[Tuple[str, str, bool]] = []
    seen = set()
    for child in root:
        if child.tag != "string":
            # plurals、string-array 目前沒有用到；用到時這支檢查要先補上
            report.add(where, "<%s> is not checked by this script yet; extend tools/l10n/check.py" % child.tag)
            continue
        name = child.get("name", "")
        if not name:
            report.add(where, "<string> without a name")
            continue
        if name in seen:
            report.add(where, "duplicate key %s" % name)
            continue
        seen.add(name)
        text = "".join(child.itertext())
        entries.append((name, text, child.get("translatable") != "false"))
    return entries


def check_android_text(where: str, name: str, text: str, report: Report) -> None:
    if not text.strip():
        report.add(where, "%s is empty" % name)
        return
    quoted = len(text) >= 2 and text.startswith('"') and text.endswith('"')
    if not quoted:
        # 整句用雙引號包起來時，裡面的 ' 不用反斜線
        if unescaped(text, "'"):
            report.add(where, "%s has an apostrophe without a backslash (write \\')" % name)
        if unescaped(text, '"'):
            report.add(where, "%s has a double quote without a backslash (write \\\")" % name)
    if text[0] in "@?":
        report.add(where, "%s starts with %s, which Android reads as a reference (write \\%s)" % (name, text[0], text[0]))
    found, unnumbered = placeholders(text)
    if len(found) > 1 and unnumbered:
        report.add(where, "%s has several arguments; give each a position (%%1$s, %%2$d)" % name)


def android_locale(qualifier: str) -> str:
    return ANDROID_QUALIFIER_TO_LOCALE.get(qualifier, qualifier)


def check_android(root: Path, report: Report) -> Optional[str]:
    res = root / "android" / "app" / "src" / "main" / "res"
    default_path = res / "values" / "strings.xml"
    if not default_path.is_file():
        report.add(str(default_path), "missing")
        return None
    default = read_android(default_path, report)
    if default is None:
        return None

    wanted = [name for name, _text, translatable in default if translatable]
    fixed = [name for name, _text, translatable in default if not translatable]
    default_text = {name: text for name, text, _translatable in default}
    for name, text, _translatable in default:
        check_android_text(str(default_path), name, text, report)
    for name, expected in ANDROID_FIXED.items():
        if default_text.get(name) != expected:
            report.add(str(default_path), "%s must stay exactly \"%s\" (tools/realhost/android_drive.py matches it)" % (name, expected))

    locales = [ANDROID_DEFAULT_LOCALE]
    for folder in sorted(res.glob("values-*")):
        path = folder / "strings.xml"
        if not path.is_file():
            # values-night 之類沒有字串的資料夾
            continue
        qualifier = folder.name[len("values-"):]
        locales.append(android_locale(qualifier))
        entries = read_android(path, report)
        if entries is None:
            continue
        where = str(path)
        names = [name for name, _text, _translatable in entries]
        for name in names:
            if name in fixed:
                report.add(where, "%s is translatable=\"false\" in the default file and must not be repeated" % name)
        for name in wanted:
            if name not in names:
                report.add(where, "missing key %s" % name)
        for name in names:
            if name not in default_text:
                report.add(where, "extra key %s (not in values/strings.xml)" % name)
        if sorted(names) == sorted(wanted) and names != wanted:
            first = next(index for index, name in enumerate(names) if name != wanted[index])
            report.add(where, "keys are not in the order of values/strings.xml (first difference: %s, expected %s)" % (names[first], wanted[first]))
        for name, text, _translatable in entries:
            if name not in default_text or name in fixed:
                continue
            check_android_text(where, name, text, report)
            here, _ = placeholders(text)
            there, _ = placeholders(default_text[name])
            if here != there:
                report.add(where, "%s has arguments %s, the default has %s" % (name, show(here), show(there)))

    check_android_locale_config(root, res, locales, report)
    return "Android: %d languages (%s), %d translatable keys each, %d not translated (%s)" % (
        len(locales), ", ".join(locales), len(wanted), len(fixed), ", ".join(fixed) or "none")


def check_android_locale_config(root: Path, res: Path, locales: List[str], report: Report) -> None:
    """locales_config.xml 列的語言要和實際有翻譯的語言一樣，而且 manifest 要引用它"""
    path = res / "xml" / "locales_config.xml"
    if not path.is_file():
        report.add(str(path), "missing (Android 13+ uses it for the per-app language setting)")
        return
    try:
        config = ET.parse(str(path)).getroot()
    except (ET.ParseError, OSError) as error:
        report.add(str(path), "not well-formed XML (%s)" % error)
        return
    namespace = "{http://schemas.android.com/apk/res/android}"
    if config.tag != "locale-config":
        report.add(str(path), "root element is <%s>, expected <locale-config>" % config.tag)
        return
    listed = [item.get(namespace + "name", "") for item in config if item.tag == "locale"]
    for name in locales:
        if name not in listed:
            report.add(str(path), "language %s has a strings.xml but is not listed" % name)
    for name in listed:
        if name not in locales:
            report.add(str(path), "language %s is listed but has no strings.xml" % name)
    if len(set(listed)) != len(listed):
        report.add(str(path), "a language is listed twice")

    manifest = root / "android" / "app" / "src" / "main" / "AndroidManifest.xml"
    try:
        application = ET.parse(str(manifest)).getroot().find("application")
    except (ET.ParseError, OSError) as error:
        report.add(str(manifest), "cannot be read (%s)" % error)
        return
    reference = None if application is None else application.get(namespace + "localeConfig")
    if reference != "@xml/locales_config":
        report.add(str(manifest), "<application> needs android:localeConfig=\"@xml/locales_config\"")


# -------------------------------------------------------------------- iOS

class StringsError(Exception):
    pass


STRINGS_ESCAPES = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\", "'": "'", "0": "\0"}


def decode_strings(data: bytes) -> str:
    # Xcode 以前會存成 UTF-16，現在多半是 UTF-8；有 BOM 就照 BOM
    if data.startswith(b"\xff\xfe") or data.startswith(b"\xfe\xff"):
        return data.decode("utf-16")
    return data.decode("utf-8-sig")


def parse_strings(text: str) -> List[Tuple[str, str]]:
    """讀 "鍵" = "值"; 這種格式，認得 // 和 /* */ 註解。格式不對就丟 StringsError"""
    pairs: List[Tuple[str, str]] = []
    index = 0
    length = len(text)

    def line_of(position: int) -> int:
        return text.count("\n", 0, position) + 1

    def skip_blank(position: int) -> int:
        while position < length:
            if text[position].isspace():
                position += 1
            elif text.startswith("//", position):
                end = text.find("\n", position)
                position = length if end < 0 else end + 1
            elif text.startswith("/*", position):
                end = text.find("*/", position + 2)
                if end < 0:
                    raise StringsError("line %d: comment is never closed" % line_of(position))
                position = end + 2
            else:
                break
        return position

    def quoted(position: int) -> Tuple[str, int]:
        if position >= length or text[position] != '"':
            raise StringsError("line %d: expected a quoted string" % line_of(min(position, length - 1)))
        start = position
        position += 1
        out: List[str] = []
        while position < length:
            char = text[position]
            if char == '"':
                return "".join(out), position + 1
            if char == "\\":
                position += 1
                if position >= length:
                    break
                escape = text[position]
                if escape in ("U", "u"):
                    digits = text[position + 1:position + 5]
                    if not re.fullmatch(r"[0-9a-fA-F]{4}", digits):
                        raise StringsError("line %d: bad \\U escape" % line_of(position))
                    out.append(chr(int(digits, 16)))
                    position += 5
                    continue
                out.append(STRINGS_ESCAPES.get(escape, escape))
                position += 1
                continue
            out.append(char)
            position += 1
        raise StringsError("line %d: string is never closed" % line_of(start))

    while True:
        index = skip_blank(index)
        if index >= length:
            return pairs
        key, index = quoted(index)
        index = skip_blank(index)
        if index >= length or text[index] != "=":
            raise StringsError("line %d: expected = after \"%s\"" % (line_of(min(index, length - 1)), key))
        index = skip_blank(index + 1)
        value, index = quoted(index)
        index = skip_blank(index)
        if index >= length or text[index] != ";":
            raise StringsError("line %d: expected ; after the value of \"%s\"" % (line_of(min(index, length - 1)), key))
        index += 1
        pairs.append((key, value))


def check_ios(root: Path, report: Report) -> Optional[str]:
    resources = root / "ios" / "TailDesk" / "Resources"
    files = sorted(resources.glob("*.lproj/Localizable.strings"))
    if not files:
        return None
    tables: Dict[str, Dict[str, str]] = {}
    for path in files:
        language = path.parent.name[:-len(".lproj")]
        try:
            pairs = parse_strings(decode_strings(path.read_bytes()))
        except (StringsError, UnicodeError, OSError) as error:
            report.add(str(path), "cannot be read (%s)" % error)
            continue
        table: Dict[str, str] = {}
        for key, value in pairs:
            if key in table:
                report.add(str(path), "duplicate key %s" % key)
            table[key] = value
            if not value.strip():
                report.add(str(path), "%s is empty" % key)
            found, unnumbered = placeholders(value)
            if len(found) > 1 and unnumbered:
                report.add(str(path), "%s has several arguments; give each a position (%%1$@, %%2$@)" % key)
        tables[language] = table
    if not tables:
        return None

    # 以英文為準；沒有英文時（不應該發生）用排序後的第一個
    base_name = "en" if "en" in tables else sorted(tables)[0]
    if "en" not in tables:
        report.add(str(resources), "en.lproj/Localizable.strings is missing (English is the fallback language)")
    base = tables[base_name]
    for language in sorted(tables):
        if language == base_name:
            continue
        table = tables[language]
        where = str(resources / (language + ".lproj") / "Localizable.strings")
        for key in base:
            if key not in table:
                report.add(where, "missing key %s" % key)
        for key in table:
            if key not in base:
                report.add(where, "extra key %s (not in %s.lproj)" % (key, base_name))
        for key, value in table.items():
            if key not in base:
                continue
            here, _ = placeholders(value)
            there, _ = placeholders(base[key])
            if here != there:
                report.add(where, "%s has arguments %s, %s has %s" % (key, show(here), base_name, show(there)))
    return "iOS: %d languages (%s), %d keys each" % (len(tables), ", ".join(sorted(tables)), len(base))


# ------------------------------------------------------------------- 入口

def main() -> int:
    parser = argparse.ArgumentParser(description="Check the Android and iOS string tables.")
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2],
                        help="repository root (default: two levels above this script)")
    args = parser.parse_args()
    root = args.root

    report = Report()
    android = check_android(root, report)
    ios = check_ios(root, report)

    if report.problems:
        for problem in report.problems:
            # 路徑印成相對於版本庫根目錄的，比較好讀
            print(problem.replace(str(root) + "/", "", 1))
        print("l10n check: %d problem(s)" % len(report.problems))
        return 1
    print(android)
    print(ios if ios else "iOS: no Localizable.strings under ios/TailDesk/Resources yet, skipped")
    print("l10n check: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
